import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

public struct RecordingGIFInfo: Sendable {
  public let width: Int
  public let height: Int
  public let frameCount: Int
  public let duration: Double
}

/// Export only Capture's short, silent screen recordings. All delays are
/// derived from the media timeline, including holds on a stationary screen.
public enum RecordingGIF {
  public static let maximumBytes = 320 * 1024 * 1024
  public static let maximumFrames = 225
  public static let maximumDimension = 960
  public static let maximumDuration = 15.0
  public static let minimumDelay = 0.02
  private enum Failure: LocalizedError {
    case options, source, destination, output
    var errorDescription: String? {
      switch self {
      case .options: "GIF 参数无效，请重新选择尺寸、帧率与时长。"
      case .source: "无法解码 GIF 录制原片，请检查文件。"
      case .destination: "无法写入 GIF，请检查可用空间或已有文件。"
      case .output: "GIF 动图不完整或无法播放。"
      }
    }
  }

  private static func validateFile(_ url: URL, maxBytes: Int) throws {
    guard url.isFileURL else { throw Failure.source }
    let attrs = try url.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard attrs.isRegularFile == true, attrs.isSymbolicLink != true,
      let size = attrs.fileSize, (1...maxBytes).contains(size)
    else { throw Failure.source }
  }

  public static func encode(
    source: URL, destination: URL, maximumEdge: Int, fps: Int, maximumSeconds: Int
  ) async throws -> RecordingGIFInfo {
    try Task.checkCancellation()
    guard [640, 960].contains(maximumEdge), [10, 15].contains(fps),
      [5, 10, 15].contains(maximumSeconds)
    else { throw Failure.options }
    let folder = destination.deletingLastPathComponent()
    let fm = FileManager.default
    guard destination.isFileURL, destination.pathExtension.lowercased() == "gif",
      !fm.fileExists(atPath: destination.path),
      try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
    else { throw Failure.destination }
    try validateFile(source, maxBytes: 256 * 1024 * 1024)
    let asset = AVURLAsset(url: source)
    let duration = try await asset.load(.duration).seconds
    let videos = try await asset.loadTracks(withMediaType: .video)
    guard duration.isFinite, duration > 0, duration <= 30, videos.count == 1,
      let track = videos.first, try await asset.loadTracks(withMediaType: .audio).isEmpty,
      try await track.load(.preferredTransform).isIdentity
    else { throw Failure.source }
    let formats = try await track.load(.formatDescriptions)
    guard let format = formats.first, formats.count == 1,
      CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264
    else { throw Failure.source }
    let size = CMVideoFormatDescriptionGetDimensions(format)
    let w = Int(size.width)
    let h = Int(size.height)
    guard (2...3840).contains(w), (2...3840).contains(h), w * h <= 3840 * 2160
    else { throw Failure.source }
    let factor = min(1, Double(maximumEdge) / Double(max(w, h)))
    let width = max(1, Int((Double(w) * factor).rounded()))
    let height = max(1, Int((Double(h) * factor).rounded()))
    let end = min(duration, Double(maximumSeconds))
    let frames = try schedule(asset, track: track, end: end, fps: fps)
    let temp = folder.appendingPathComponent(".gif-\(UUID().uuidString).gif")
    defer { try? fm.removeItem(at: temp) }
    try write(asset, track: track, frames: frames, width: width, height: height, to: temp)
    let result = try inspect(temp)
    guard result.width == width, result.height == height, result.frameCount == frames.count,
      result.duration == Double(frames.reduce(0) { $0 + $1.ticks }) / 100
    else { throw Failure.output }
    try Task.checkCancellation()
    // Publish a verified sibling, without a check-then-overwrite race.
    guard renamex_np(temp.path, destination.path, UInt32(RENAME_EXCL)) == 0
    else { throw Failure.destination }
    return result
  }

  private struct Frame {
    let time: CMTime
    var ticks: Int
  }

  /// Sort compressed timestamps into display order before decoding. A long
  /// gap costs one held frame, not hundreds of pixel copies.
  private static func schedule(_ asset: AVAsset, track: AVAssetTrack, end: Double, fps: Int)
    throws -> [Frame]
  {
    let reader = try AVAssetReader(asset: asset)
    let samples = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    samples.alwaysCopiesSampleData = false
    guard reader.canAdd(samples) else { throw Failure.source }
    reader.add(samples)
    guard reader.startReading() else { throw Failure.source }
    defer { reader.cancelReading() }
    var times: [CMTime] = []
    while let sample = samples.copyNextSampleBuffer() {
      try Task.checkCancellation()
      // Fragmented MOV also emits start/end marker buffers with no media PTS.
      guard sample.numSamples > 0 else { continue }
      let time = sample.presentationTimeStamp
      guard time.isNumeric, time.seconds >= 0, time.seconds <= 30, times.count < 2048
      else { throw Failure.source }
      times.append(time)
    }
    guard reader.status == .completed, !times.isEmpty else { throw Failure.source }
    times.sort()
    guard times[0].seconds < end else { throw Failure.source }
    let count = max(2, Int((end * Double(fps)).rounded()))
    let totalTicks = max(4, Int((end * 100).rounded()))
    var index = 0
    var previousTick = 0
    var plan = [Frame]()
    for slot in 0..<count {
      // A slightly late frame at a cadence boundary is closer to that
      // boundary than the previous one. Never advance past the clip.
      let time = end * (slot == 0 ? 0 : Double(slot) + 0.5) / Double(count)
      while index + 1 < times.count && times[index + 1].seconds <= time + 0.000_001 { index += 1 }
      // Round absolute boundaries, not individual delays (15 fps → 7/6/7 ticks).
      let tick = (totalTicks * (slot + 1) + count / 2) / count
      let delay = tick - previousTick
      if plan.last?.time == times[index] {
        plan[plan.count - 1].ticks += delay
      } else {
        plan.append(Frame(time: times[index], ticks: delay))
      }
      previousTick = tick
    }
    if plan.count == 1 {
      plan[0].ticks = totalTicks / 2
      plan.append(Frame(time: times[0], ticks: totalTicks - plan[0].ticks))
    }
    return plan
  }

  private static func write(
    _ asset: AVAsset, track: AVAssetTrack, frames: [Frame], width: Int, height: Int, to url: URL
  ) throws {
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { throw Failure.source }
    reader.add(output)
    guard reader.startReading() else { throw Failure.source }
    defer { reader.cancelReading() }
    // A multi-frame ImageIO destination retains the entire animation at
    // finalize. Encode one opaque frame at a time and stream the GIF89a file.
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil,
        attributes: [.posixPermissions: 0o600])
    else { throw Failure.destination }
    let sink = try FileHandle(forWritingTo: url)
    defer { try? sink.close() }
    var header = Data("GIF89a".utf8)
    header.append(contentsOf: littleEndian(width) + littleEndian(height))
    header.append(contentsOf: [0x70, 0, 0])  // RGB, no global palette.
    header.append(contentsOf: [0x21, 0xff, 11])
    header.append(contentsOf: "NETSCAPE2.0".utf8)
    header.append(contentsOf: [3, 1, 0, 0, 0])  // Infinite loop.
    try sink.write(contentsOf: header)
    var index = 0
    while index < frames.count, let sample = output.copyNextSampleBuffer() {
      try Task.checkCancellation()
      guard sample.numSamples > 0, sample.presentationTimeStamp == frames[index].time else {
        continue
      }
      try autoreleasepool {
        guard let buffer = sample.imageBuffer else { throw Failure.source }
        var raw: CGImage?
        guard VTCreateCGImageFromCVPixelBuffer(buffer, options: nil, imageOut: &raw) == noErr,
          let raw,
          let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.source }
        ctx.interpolationQuality = .high
        ctx.draw(raw, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage() else { throw Failure.source }
        repeat {
          try appendFrame(image, ticks: frames[index].ticks, to: sink)
          index += 1
        } while index < frames.count && sample.presentationTimeStamp == frames[index].time
      }
    }
    guard index == frames.count else { throw Failure.source }
    try Task.checkCancellation()
    try sink.write(contentsOf: Data([0x3b]))
  }

  private static func littleEndian(_ value: Int) -> [UInt8] {
    [UInt8(value & 255), UInt8(value >> 8)]
  }

  /// ImageIO supplies palette selection, quantization and LZW compression.
  /// Convert its single-image global palette to a local table. Only parse
  /// in-process ImageIO output; external data goes through inspect(_:).
  private static func appendFrame(_ image: CGImage, ticks: Int, to sink: FileHandle) throws {
    let bytes = NSMutableData()
    guard
      let encoder = CGImageDestinationCreateWithData(
        bytes, UTType.gif.identifier as CFString, 1, nil)
    else { throw Failure.destination }
    CGImageDestinationAddImage(encoder, image, nil)
    guard CGImageDestinationFinalize(encoder) else { throw Failure.destination }
    let data = bytes as Data
    guard data.count > 24, data.last == 0x3b else { throw Failure.output }
    let global = data[10]
    let table = 13..<(13 + (global & 0x80 != 0 ? 6 << (global & 7) : 0))
    var index = table.upperBound
    // Skip metadata sub-blocks, including ImageIO's zero-delay frame control.
    while index < data.count && data[index] == 0x21 {
      index += 2
      while index < data.count && data[index] != 0 { index += 1 + Int(data[index]) }
      index += 1
    }
    guard index + 10 < data.count, data[index] == 0x2c else { throw Failure.output }
    var block = Data([0x21, 0xf9, 4, 4])  // Opaque full-size frame; leave in place.
    block.append(contentsOf: littleEndian(ticks) + [0, 0])
    block.append(data[index..<(index + 9)])
    let flags = data[index + 9]
    if flags & 0x80 != 0 {
      block.append(flags)  // Already uses a local table.
    } else {
      guard !table.isEmpty else { throw Failure.output }
      block.append(0x80 | (flags & 0x40) | (global & 7))
      block.append(data[table])
    }
    block.append(data[(index + 10)..<(data.count - 1)])  // Image blocks without the trailer.
    try sink.write(contentsOf: block)
  }

  /// Decodes each frame with caching disabled. Run off the main actor.
  public static func inspect(_ url: URL) throws -> RecordingGIFInfo {
    try Task.checkCancellation()
    try validateFile(url, maxBytes: maximumBytes)
    // Some decoders can display a valid prefix without the GIF trailer.
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    let length = try file.seekToEnd()
    guard length > 13 else { throw Failure.output }
    try file.seek(toOffset: length - 1)
    guard try file.read(upToCount: 1)?.first == 0x3b else { throw Failure.output }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
      CGImageSourceGetType(source) as String? == UTType.gif.identifier,
      CGImageSourceGetStatus(source) == .statusComplete,
      let header = CGImageSourceCopyProperties(source, options) as? [CFString: Any],
      let animation = header[kCGImagePropertyGIFDictionary] as? [CFString: Any],
      animation[kCGImagePropertyGIFLoopCount] as? Int == 0
    else { throw Failure.output }
    let count = CGImageSourceGetCount(source)
    guard (2...maximumFrames).contains(count) else { throw Failure.output }
    var ticks = 0
    var width = 0
    var height = 0
    for i in 0..<count {
      try Task.checkCancellation()
      try autoreleasepool {
        guard
          let props = CGImageSourceCopyPropertiesAtIndex(source, i, options) as? [CFString: Any],
          let w = props[kCGImagePropertyPixelWidth] as? Int, (1...maximumDimension).contains(w),
          let h = props[kCGImagePropertyPixelHeight] as? Int, (1...maximumDimension).contains(h),
          i == 0 || (w == width && h == height),
          let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any],
          let delay = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double,
          delay.isFinite, (minimumDelay...maximumDuration).contains(delay),
          let image = CGImageSourceCreateImageAtIndex(source, i, options),
          image.width == w, image.height == h, image.dataProvider?.data != nil,
          CGImageSourceGetStatusAtIndex(source, i) == .statusComplete
        else { throw Failure.output }
        width = w
        height = h
        ticks += Int((delay * 100).rounded())
      }
    }
    let duration = Double(ticks) / 100
    guard duration <= maximumDuration else { throw Failure.output }
    return RecordingGIFInfo(width: width, height: height, frameCount: count, duration: duration)
  }
}
