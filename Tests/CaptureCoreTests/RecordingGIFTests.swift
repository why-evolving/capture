import AVFoundation
import Foundation
import ImageIO
import Testing

@testable import CaptureCore

@Suite(.serialized)
struct RecordingGIFTests {
  private func fixture(
    _ url: URL, width: Int = 128, height: Int = 96, ticks: [Int], end: Int
  ) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: [AVVideoExpectedSourceFrameRateKey: 30],
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      ])
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let pool = try #require(adaptor.pixelBufferPool)
    for (i, tick) in ticks.enumerated() {
      for _ in 0..<1000 where !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(2))
      }
      var value: CVPixelBuffer?
      try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &value) == kCVReturnSuccess)
      let buffer = try #require(value)
      CVPixelBufferLockBaseAddress(buffer, [])
      let base = try #require(CVPixelBufferGetBaseAddress(buffer))
      let row = CVPixelBufferGetBytesPerRow(buffer)
      let color: UInt32 = i.isMultiple(of: 2) ? 0xffff_0000 : 0xff00_00ff
      base.initializeMemory(as: UInt32.self, repeating: color, count: row * height / 4)
      CVPixelBufferUnlockBaseAddress(buffer, [])
      try #require(
        adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(tick), timescale: 30)))
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(value: Int64(end), timescale: 30))
    await writer.finishWriting()
    try #require(writer.status == .completed)
  }

  private func withFiles(_ test: (URL, URL) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    try await test(
      root.appendingPathComponent("source.mov"), root.appendingPathComponent("recording.gif"))
  }

  private func red(_ source: CGImageSource, _ frame: Int) throws -> Int {
    let image = try #require(CGImageSourceCreateImageAtIndex(source, frame, nil))
    let ctx = try #require(
      CGContext(
        data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Int(try #require(ctx.data).assumingMemoryBound(to: UInt8.self)[0])
  }

  @Test func holdsSparseFramesAndClampsDuration() async throws {
    try await withFiles { source, destination in
      try await fixture(source, width: 720, height: 900, ticks: [0, 60, 156], end: 165)
      let info = try await RecordingGIF.encode(
        source: source, destination: destination, maximumEdge: 640, fps: 10, maximumSeconds: 5)
      #expect(info.width == 512 && info.height == 640)
      #expect(info.frameCount == 2 && info.duration == 5)
      let gif = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
      #expect(try red(gif, 0) > 220)
      #expect(try red(gif, 1) < 35)
      let props = try #require(CGImageSourceCopyPropertiesAtIndex(gif, 0, nil) as? [CFString: Any])
      let frame = try #require(props[kCGImagePropertyGIFDictionary] as? [CFString: Any])
      #expect(frame[kCGImagePropertyGIFDelayTime] as? Double == 2)
      let animation = try #require(CGImageSourceCopyProperties(gif, nil) as? [CFString: Any])
      let header = try #require(animation[kCGImagePropertyGIFDictionary] as? [CFString: Any])
      #expect(header[kCGImagePropertyGIFLoopCount] as? Int == 0)
    }
  }

  @Test func subsecondDurationDoesNotDriftOrUpscale() async throws {
    try await withFiles { source, destination in
      try await fixture(source, ticks: Array(stride(from: 0, to: 24, by: 2)), end: 24)
      let info = try await RecordingGIF.encode(
        source: source, destination: destination, maximumEdge: 960, fps: 15, maximumSeconds: 15)
      #expect(info.width == 128 && info.height == 96)
      #expect(info.frameCount == 12)
      #expect(abs(info.duration - 0.8) < 0.001)
      let gif = try #require(CGImageSourceCreateWithURL(destination as CFURL, nil))
      #expect(try red(gif, 0) > 220)
      #expect(try red(gif, 11) < 35)
    }
  }

  @Test func singleFrameAndFailuresPreserveFiles() async throws {
    try await withFiles { source, destination in
      try await fixture(source, ticks: [0], end: 9)
      let original = try Data(contentsOf: source)
      let info = try await RecordingGIF.encode(
        source: source, destination: destination, maximumEdge: 960, fps: 15, maximumSeconds: 10)
      #expect(info.frameCount == 2 && abs(info.duration - 0.3) < 0.001)
      let data = try Data(contentsOf: destination)
      await #expect(throws: (any Error).self) {
        try await RecordingGIF.encode(
          source: source, destination: destination, maximumEdge: 960, fps: 15, maximumSeconds: 10)
      }
      #expect(try Data(contentsOf: destination) == data)
      try data.prefix(data.count / 2).write(to: destination)
      #expect(throws: (any Error).self) { try RecordingGIF.inspect(destination) }
      try FileManager.default.removeItem(at: destination)
      await #expect(throws: (any Error).self) {
        try await RecordingGIF.encode(
          source: source, destination: destination, maximumEdge: 960, fps: 0, maximumSeconds: 10)
      }
      let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await RecordingGIF.encode(
          source: source, destination: destination, maximumEdge: 960, fps: 15, maximumSeconds: 10)
      }
      await #expect(throws: CancellationError.self) { try await cancelled.value }
      #expect(!FileManager.default.fileExists(atPath: destination.path))
      #expect(try Data(contentsOf: source) == original)
    }
  }
}
