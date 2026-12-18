@preconcurrency import AVFoundation
import CaptureCore
import Foundation

extension RecordingFiles {
  /// Encode rather than copying keyframes: a cut must not carry content before the selected in-point.
  /// No source.mov is published; an interrupted edit can always be regenerated from the original.
  static func exportClip(
    _ clip: RecordingClip, from source: RecordingEntry, root: URL,
    availableBytes: @Sendable (URL) -> Int64 = { RecordingFiles.freeBytes(at: $0) }
  ) async throws
    -> RecordingEntry
  {
    try Task.checkCancellation()
    guard root.isFileURL, source.completed, !source.options.isGIF, source.options.isValid,
      source.directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
      source.directory.lastPathComponent == source.id.uuidString
    else { throw RecordingError.message("请选择最近作品中的 MP4 原片。") }
    try rejectLink(root)
    try rejectLink(source.directory)
    try rejectLink(source.url)
    let attrs = try source.url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard attrs.isRegularFile == true, let bytes = attrs.fileSize,
      (1...(64 * 1024 * 1024 * 1024)).contains(bytes)
    else { throw RecordingError.message("原片大小异常。") }
    let asset = AVURLAsset(url: source.url)
    let duration = try await asset.load(.duration)
    let videos = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    guard clip.isValid(for: duration.seconds), videos.count == 1, let video = videos.first,
      audio.count <= 1, try await video.load(.preferredTransform).isIdentity
    else { throw RecordingError.message("请重新打开原片并检查选段时长。") }
    let size = try await video.load(.naturalSize)
    guard (2...3840).contains(size.width), (2...3840).contains(size.height),
      size.width * size.height <= 3840 * 2160
    else { throw RecordingError.message("原片尺寸异常。") }

    var options = source.options
    options.format = clip.format
    if options.isGIF {
      options.gifQuality = clip.profile
      options.gifLimit = 15
    }
    let composition = AVMutableComposition()
    let full = CMTimeRange(start: .zero, duration: duration)
    let start = CMTime(seconds: clip.start, preferredTimescale: 60_000)
    let end = min(duration, CMTime(seconds: clip.end, preferredTimescale: 60_000))
    let range = CMTimeRange(start: start, end: end)
    // Keep the original timeline intact until export. A long held frame may begin well before start.
    guard
      let track = composition.addMutableTrack(
        withMediaType: .video,
        preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw RecordingError.message("无法创建剪辑视频轨道。") }
    try track.insertTimeRange(full, of: video, at: .zero)
    var withAudio = false
    if !options.isGIF, let sound = audio.first {
      let available = try await sound.load(.timeRange)
      let audible = CMTimeRangeGetIntersection(range, otherRange: available)
      if audible.duration > .zero {
        guard
          let dest = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw RecordingError.message("无法保留原片声音。") }
        try dest.insertTimeRange(audible, of: sound, at: audible.start)
        withAudio = true
      }
    }
    if !withAudio {
      options.microphone = false
      options.computerAudio = false
    }
    guard
      let exporter = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetHighestQuality)
    else { throw RecordingError.message("无法创建剪辑编码器。") }
    let render = AVMutableVideoComposition()
    render.renderSize = size
    render.frameDuration = CMTime(value: 1, timescale: CMTimeScale(source.options.captureFPS))
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = full
    instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: track)]
    render.instructions = [instruction]
    exporter.videoComposition = render
    exporter.timeRange = range
    exporter.outputFileType = .mp4
    exporter.shouldOptimizeForNetworkUse = true

    try Task.checkCancellation()
    guard availableBytes(root) >= RecordingLimits.startFreeBytes else {
      throw RecordingError.message("请先腾出至少 512 MB 可用空间后重试。")
    }
    var result = try create(root: root, options: options, isClip: true)
    var published = false
    defer { if !published { try? delete(result, root: root) } }
    result.completed = true
    let temp = result.directory.appendingPathComponent("segment.mp4")
    defer { try? FileManager.default.removeItem(at: temp) }
    exporter.outputURL = temp
    await withTaskCancellationHandler {
      await exporter.export()
    } onCancel: {
      exporter.cancelExport()
    }
    try Task.checkCancellation()
    guard exporter.status == .completed else {
      throw exporter.error ?? RecordingError.message("无法生成选段，原片仍在最近作品中。")
    }
    let info = try await inspect(temp)
    guard abs(info.duration - clip.length) <= 0.05, info.size == size,
      info.audioTracks == (withAudio ? 1 : 0)
    else { throw RecordingError.message("副本时长、尺寸或音轨校验失败。") }
    try Task.checkCancellation()
    if options.isGIF {
      let image = try await RecordingGIF.encode(
        source: temp, destination: result.url, maximumEdge: clip.profile.maximumEdge,
        fps: clip.profile.fps, maximumSeconds: 15)
      guard abs(image.duration - clip.length) <= 0.02 else {
        throw RecordingError.message("GIF 时长校验失败，请重新选择范围。")
      }
    } else {
      try FileManager.default.moveItem(at: temp, to: result.url)
    }
    try Task.checkCancellation()
    published = true
    return result
  }
}
