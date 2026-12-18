import AVFoundation
import AppKit
import CaptureCore
import Foundation
import UniformTypeIdentifiers

struct RecordingEntry: Identifiable, Equatable, Sendable {
  let id: UUID
  let directory: URL
  let created: Date
  let options: RecordingOptions
  var completed: Bool
  var isClip = false
  var fileExtension: String { options.isGIF ? "gif" : "mp4" }
  var url: URL {
    directory.appendingPathComponent(completed ? "recording." + fileExtension : "source.mov")
  }
  var title: String { created.formatted(date: .abbreviated, time: .standard) }
  var detail: String {
    guard completed else { return "原片保留 · 可重试导出" }
    let quality =
      options.isGIF ? options.gifProfile.label : (options.quality == .high ? "4K" : "1080p")
    let kind = isClip ? "剪辑副本" : options.scope.label
    return "\(kind) · \(quality) · \(options.captureFPS) fps · \(options.audioLabel)"
  }
  var suggestedName: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd-HHmmss"
    return "\(isClip ? "录屏剪辑" : "录屏")-\(formatter.string(from: created)).\(fileExtension)"
  }

  // A just-encoded GIF has already been decoded and verified. Don't do it
  // twice on stop. This cache is deliberately not saved to session.json.
  fileprivate struct VerifiedGIF: Sendable {
    let duration: Double
    let size: CGSize
    let bytes: Int
    let modified: Date
  }
  fileprivate var verifiedGIF: VerifiedGIF?

  init(id: UUID, directory: URL, created: Date, options: RecordingOptions, completed: Bool,
       isClip: Bool = false) {
    self.id = id
    self.directory = directory
    self.created = created
    self.options = options
    self.completed = completed
    self.isClip = isClip
  }
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.id == rhs.id && lhs.directory == rhs.directory && lhs.created == rhs.created
      && lhs.options == rhs.options && lhs.completed == rhs.completed && lhs.isClip == rhs.isClip
  }
}
enum RecordingFiles {
  struct Metadata: Codable {
    let version: Int
    let id: UUID
    let created: Date
    let options: RecordingOptions
    var isClip: Bool?
  }
  static var defaultRoot: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Capture/Recordings", isDirectory: true)
  }
  static func create(root: URL, options: RecordingOptions, isClip: Bool = false) throws -> RecordingEntry {
    guard options.isValid else { throw RecordingError.message("录屏选项无效。") }
    let options = options.effective
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try rejectLink(root)
    guard
      try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).count
        < 500
    else { throw RecordingError.message("本地录屏达到500个，请先在最近录屏中清理不需要的作品。") }
    let id = UUID()
    let date = Date()
    let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    // Older builds must not retry an interrupted GIF session as an MP4.
    let metadata = Metadata(version: options.isGIF ? 2 : 1, id: id, created: date, options: options,
      isClip: isClip ? true : nil)
    do {
      try encoder.encode(metadata).write(
        to: dir.appendingPathComponent("session.json"), options: .atomic)
    } catch {
      _ = rmdir(dir.path)
      throw error
    }
    return RecordingEntry(id: id, directory: dir, created: date, options: options, completed: false,
      isClip: isClip)
  }
  static func rejectLink(_ url: URL) throws {
    guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
      throw RecordingError.message("录屏目录或文件不能是符号链接。")
    }
  }
  static func entries(root: URL) throws -> [RecordingEntry] {
    guard FileManager.default.fileExists(atPath: root.path) else { return [] }
    try rejectLink(root)
    let children = try FileManager.default.contentsOfDirectory(
      at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
      options: .skipsHiddenFiles)
    guard children.count <= 500 else { throw RecordingError.message("录屏目录数量超限，请在Finder中检查。") }
    var result: [RecordingEntry] = []
    for dir in children {
      guard let id = UUID(uuidString: dir.lastPathComponent),
        (try? dir.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])).map({
          $0.isSymbolicLink != true && $0.isDirectory == true
        }) == true
      else { continue }
      let meta = dir.appendingPathComponent("session.json")
      guard (try? rejectLink(meta)) != nil,
        (try? meta.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
        let data = try? BoundedFile.read(meta, limit: 65536),
        let m = try? JSONDecoder().decode(Metadata.self, from: data),
        m.version == (m.options.isGIF ? 2 : 1), m.id == id,
        m.options.isValid, m.created.timeIntervalSince1970.isFinite,
        m.created.timeIntervalSince1970 > 0, m.created < Date().addingTimeInterval(86400)
      else { continue }
      var entry = RecordingEntry(
        id: id, directory: dir, created: m.created, options: m.options.effective, completed: true,
        isClip: m.isClip == true)
      if !FileManager.default.fileExists(atPath: entry.url.path) { entry.completed = false }
      let file = entry.url
      guard (try? rejectLink(file)) != nil,
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        values.isRegularFile == true
      else { continue }
      // Don't decode every frame of every GIF in a large recording library.
      // Full playback validation runs when the user opens a recovered file.
      if entry.completed && entry.options.isGIF {
        guard let bytes = values.fileSize, (1...RecordingGIF.maximumBytes).contains(bytes) else {
          continue
        }
      }
      result.append(entry)
    }
    return result.sorted { $0.created > $1.created }
  }
  static func delete(_ entry: RecordingEntry, root: URL) throws {
    try rejectLink(root)
    try rejectLink(entry.directory)
    guard
      entry.directory.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL,
      entry.directory.lastPathComponent == entry.id.uuidString
    else { throw RecordingError.message("拒绝删除录屏目录以外的文件。") }
    try FileManager.default.removeItem(at: entry.directory)
  }
  static func freeBytes(at url: URL) -> Int64 {
    ((try? FileManager.default.attributesOfFileSystem(forPath: url.path)[.systemFreeSize])
      as? NSNumber)?.int64Value ?? 0
  }
  static func finish(_ entry: RecordingEntry) async throws -> RecordingEntry {
    guard !entry.completed, entry.options.isValid else {
      throw RecordingError.message("请选择待恢复的录屏。")
    }
    let source = entry.directory.appendingPathComponent("source.mov")
    var result = entry
    result.completed = true
    let target = result.url
    try rejectLink(entry.directory)
    try rejectLink(source)
    if entry.options.isGIF {
      let profile = entry.options.gifProfile
      let info = try await RecordingGIF.encode(
        source: source, destination: target, maximumEdge: profile.maximumEdge, fps: profile.fps,
        maximumSeconds: entry.options.gifSeconds)
      let properties = try target.resourceValues(forKeys: [
        .fileSizeKey, .contentModificationDateKey,
      ])
      if let bytes = properties.fileSize, let modified = properties.contentModificationDate {
        result.verifiedGIF = .init(
          duration: info.duration, size: CGSize(width: info.width, height: info.height),
          bytes: bytes, modified: modified)
      }
      // The encoder publishes its verified sibling atomically or throws.
      try? FileManager.default.removeItem(at: source)
      return result
    }
    let asset = AVURLAsset(url: source)
    let composition = AVMutableComposition()
    let duration = try await asset.load(.duration)
    guard duration.seconds.isFinite, duration.seconds > 0,
      duration.seconds <= RecordingLimits.maximumSeconds + 30,
      let video = try await asset.loadTracks(withMediaType: .video).first,
      let output = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { throw RecordingError.message("原片没有有效视频，已保留供检查。") }
    let range = CMTimeRange(start: .zero, duration: duration)
    try output.insertTimeRange(range, of: video, at: .zero)
    let audios = try await asset.loadTracks(withMediaType: .audio)
    guard audios.count <= 2 else { throw RecordingError.message("原片音轨数量异常。") }
    var params: [AVAudioMixInputParameters] = []
    for track in audios {
      guard
        let dest = composition.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { throw RecordingError.message("无法创建混音轨道。") }
      let available = try await track.load(.timeRange)
      let intersection = CMTimeRangeGetIntersection(range, otherRange: available)
      if intersection.duration > CMTime.zero {
        try dest.insertTimeRange(intersection, of: track, at: intersection.start)
      }
      let p = AVMutableAudioMixInputParameters(track: dest)
      // Writer input order is computer first, microphone second. No enabled track is omitted.
      let metadata = try await track.load(.metadata)
      var source: String?
      for item in metadata where item.commonKey == .commonKeyTitle {
        source = try await item.load(.stringValue)
      }
      guard source == "capture.computer" || source == "capture.microphone" else {
        throw RecordingError.message("原片音源标记缺失，未猜测混音音量。")
      }
      let gain =
        source == "capture.computer" ? entry.options.computerVolume : entry.options.microphoneVolume
      p.setVolume(Float(gain * (audios.count == 2 ? 0.35 : 1)), at: .zero)
      params.append(p)
    }
    guard
      let exporter = AVAssetExportSession(
        asset: composition, presetName: AVAssetExportPresetHighestQuality)
    else { throw RecordingError.message("无法创建MP4编码器。") }
    let temp = entry.directory.appendingPathComponent("export-" + UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: temp) }
    let mix = AVMutableAudioMix()
    mix.inputParameters = params
    exporter.audioMix = mix
    exporter.outputFileType = .mp4
    exporter.outputURL = temp
    exporter.shouldOptimizeForNetworkUse = true
    await exporter.export()
    guard exporter.status == .completed else {
      throw exporter.error ?? RecordingError.message("MP4导出未完成，原片已保留，可重试。")
    }
    _ = try await inspect(temp)
    guard !Task.isCancelled else { throw CancellationError() }
    if FileManager.default.fileExists(atPath: target.path) {
      throw RecordingError.message("已存在完成文件，请重新打开最近录屏。")
    }
    try FileManager.default.moveItem(at: temp, to: target)
    try? FileManager.default.removeItem(at: source)
    return result
  }
  typealias Info = (duration: Double, size: CGSize, bytes: Int64, audioTracks: Int)
  static func inspect(_ entry: RecordingEntry) async throws -> Info {
    guard entry.completed else { throw RecordingError.message("录屏尚未完成。") }
    try rejectLink(entry.directory)
    if let cached = entry.verifiedGIF {
      try rejectLink(entry.url)
      let values = try entry.url.resourceValues(forKeys: [
        .fileSizeKey, .contentModificationDateKey,
      ])
      if values.fileSize == cached.bytes, values.contentModificationDate == cached.modified {
        return (cached.duration, cached.size, Int64(cached.bytes), 0)
      }
    }
    return try await inspect(entry.url)
  }
  static func inspect(_ url: URL) async throws -> Info {
    try rejectLink(url)
    if url.pathExtension.lowercased() == "gif" {
      let info = try RecordingGIF.inspect(url)
      let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      return (info.duration, CGSize(width: info.width, height: info.height), Int64(bytes), 0)
    }
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    guard duration.seconds.isFinite, duration.seconds > 0,
      let track = try await asset.loadTracks(withMediaType: .video).first
    else { throw RecordingError.message("视频文件无效。") }
    let size = try await track.load(.naturalSize)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    reader.add(output)
    guard reader.startReading(), output.copyNextSampleBuffer() != nil else {
      throw reader.error ?? RecordingError.message("视频无法解码。")
    }
    reader.cancelReading()
    return (
      duration.seconds, size, Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0),
      try await asset.loadTracks(withMediaType: .audio).count
    )
  }
  @MainActor static func copyToPasteboard(_ entry: RecordingEntry, board: NSPasteboard) throws {
    guard entry.completed else { throw RecordingError.message("录屏尚未完成。") }
    try rejectLink(entry.directory)
    try rejectLink(entry.url)
    board.clearContents()
    guard board.writeObjects([entry.url as NSURL]) else { throw CaptureFailure.clipboard }
  }
  @MainActor static func copyGIFToPasteboard(_ entry: RecordingEntry, board: NSPasteboard)
    async throws
  {
    guard entry.completed, entry.options.isGIF else { throw RecordingError.message("GIF 尚未完成。") }
    let change = board.changeCount
    let data = try await Task.detached(priority: .userInitiated) { () throws -> Data? in
      let info = try await inspect(entry)
      let limit = 32 * 1024 * 1024
      guard info.bytes <= limit else { return nil }
      return try BoundedFile.read(entry.url, limit: limit)
    }.value
    try Task.checkCancellation()
    guard change == board.changeCount else { throw RecordingError.message("剪贴板已变化，请重新复制。") }
    guard let data else { return try copyToPasteboard(entry, board: board) }
    let item = NSPasteboardItem()
    guard item.setData(data, forType: .init(UTType.gif.identifier)),
      item.setString(entry.url.absoluteString, forType: .fileURL)
    else { throw CaptureFailure.clipboard }
    board.clearContents()
    guard board.writeObjects([item]) else { throw CaptureFailure.clipboard }
  }
  static func copy(_ source: URL, to target: URL) throws {
    try rejectLink(source.deletingLastPathComponent())
    try rejectLink(source)
    guard source.standardizedFileURL != target.standardizedFileURL else { return }
    if FileManager.default.fileExists(atPath: target.path) {
      try rejectLink(target)
      guard try target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true else {
        throw RecordingError.message("保存目标是文件夹，未覆盖。")
      }
    }
    let temp = target.deletingLastPathComponent().appendingPathComponent(
      ".capture-" + UUID().uuidString + "." + source.pathExtension)
    defer { try? FileManager.default.removeItem(at: temp) }
    try FileManager.default.copyItem(at: source, to: temp)
    if FileManager.default.fileExists(atPath: target.path) {
      _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)
    } else {
      try FileManager.default.moveItem(at: temp, to: target)
    }
  }
}
