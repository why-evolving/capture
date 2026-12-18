import AppKit
import CaptureCore
import UniformTypeIdentifiers

/// Isolated file recovery and delivery checks; never touch the system pasteboard
/// or instantiate a capture stream. The MOV is written by the production writer.
@MainActor
enum GIFFileChecks {
  static func run(directory: URL, board: NSPasteboard) async throws -> [String] {
    let fm = FileManager.default
    let root = directory.appendingPathComponent("gif-check-" + UUID().uuidString, isDirectory: true)
    let saved = directory.appendingPathComponent("saved-copy.gif")
    let initialChange = board.changeCount
    var options = RecordingOptions()
    options.format = .gif
    options.gifQuality = .compact
    options.gifLimit = 5
    options.microphone = true
    options.microphoneID = "synthetic-device"
    let pending = try RecordingFiles.create(root: root, options: options)
    defer { try? fm.removeItem(at: root) }
    try RecordingChecks.require(
      pending.options.isGIF && !pending.options.computerAudio && !pending.options.microphone
        && pending.options.microphoneID == nil && options.microphone,
      "GIF 会话继承了视频音源或覆盖了视频偏好")
    let writer = try RecordingWriter(
      url: pending.url, size: CGSize(width: 160, height: 96), options: pending.options)
    for i in 0..<30 {
      let frame = try RecordingChecks.frame(time: 100 + Double(i) / 30, color: i < 15 ? 0 : 2)
      writer.queue.sync { writer.append(frame, source: .video) }
      try await Task.sleep(for: .milliseconds(4))
    }
    _ = try await writer.finish(at: 101)
    let sourceInfo = try await RecordingFiles.inspect(pending.url)
    try RecordingChecks.require(sourceInfo.audioTracks == 0, "GIF 原片不应包含音频")

    // Use the same generated source for a real v1 MP4 next to the GIF session.
    var mp4Options = RecordingOptions()
    mp4Options.computerAudio = false
    let video = try RecordingFiles.create(root: root, options: mp4Options)
    try fm.copyItem(at: pending.url, to: video.url)
    let videoResult = try await RecordingFiles.finish(video)
    try RecordingChecks.require(
      videoResult.url.lastPathComponent == "recording.mp4", "视频格式受 GIF 影响")

    // Simulate an occupied destination, then remove only our test blocker and
    // recover from the reloaded draft, not the in-memory entry.
    let blocker = pending.directory.appendingPathComponent("recording.gif")
    let sentinel = Data("occupied".utf8)
    try sentinel.write(to: blocker, options: .withoutOverwriting)
    var failed = false
    do { _ = try await RecordingFiles.finish(pending) } catch { failed = true }
    try RecordingChecks.require(
      try failed && fm.fileExists(atPath: pending.url.path)
        && Data(contentsOf: blocker) == sentinel,
      "GIF 冲突未保留原片或覆盖了既有成品")
    try fm.removeItem(at: blocker)
    guard let draft = try RecordingFiles.entries(root: root).first(where: { $0.id == pending.id }),
      !draft.completed, draft.options.isGIF, draft.options.gifSeconds == 5
    else { throw DeveloperChecks.CheckFailure("重启后未找回待恢复的 GIF 原片") }
    let completed = try await RecordingFiles.finish(draft)
    let info = try await RecordingFiles.inspect(completed)
    try RecordingChecks.require(
      completed.completed && completed.url.lastPathComponent == "recording.gif"
        && !fm.fileExists(atPath: draft.url.path) && info.size == CGSize(width: 160, height: 96)
        && abs(info.duration - 1) < 0.05 && info.audioTracks == 0 && info.bytes > 0,
      "GIF 成品尺寸、时长、格式或临时原片清理异常")
    let entries = try RecordingFiles.entries(root: root)
    guard entries.count == 2, entries.allSatisfy({ $0.completed }),
      entries.contains(where: { $0.id == video.id && !$0.options.isGIF }),
      let reopened = entries.first(where: { $0.id == pending.id && $0.options.isGIF })
    else { throw DeveloperChecks.CheckFailure("GIF 与旧版 MP4 无法同时恢复") }
    let reopenedInfo = try await RecordingFiles.inspect(reopened)
    try RecordingChecks.require(
      reopenedInfo.duration == info.duration && reopenedInfo.size == info.size
        && reopenedInfo.bytes == info.bytes && board.changeCount == initialChange,
      "重开 GIF 资料不一致或自动改写了剪贴板")
    try await RecordingGIFPlayerChecks.run(url: completed.url)

    try sentinel.write(to: saved, options: .atomic)
    try RecordingFiles.copy(completed.url, to: saved)
    let savedBytes = try Data(contentsOf: saved)
    try RecordingChecks.require(
      try savedBytes == Data(contentsOf: completed.url)
        && savedBytes.starts(with: Data("GIF".utf8)),
      "另存 GIF 未保留原始动画数据")
    try await RecordingFiles.copyGIFToPasteboard(completed, board: board)
    let copied = (board.readObjects(forClasses: [NSURL.self]) as? [URL])?.first
    try RecordingChecks.require(
      copied == completed.url && board.pasteboardItems?.count == 1
        && board.data(forType: .init(UTType.gif.identifier)) == savedBytes,
      "复制 GIF 未同时提供真实文件和完整动图")

    // Replace only the fixture's own final with a link. Neither discovery nor
    // delivery may follow it, even if the link points to a valid exported GIF.
    try fm.removeItem(at: completed.url)
    try fm.createSymbolicLink(at: completed.url, withDestinationURL: saved)
    let afterCopy = board.changeCount
    var rejected = false
    do { try await RecordingFiles.copyGIFToPasteboard(completed, board: board) } catch {
      rejected = true
    }
    let safeEntries = try RecordingFiles.entries(root: root)
    try RecordingChecks.require(
      rejected && board.changeCount == afterCopy && safeEntries.count == 1
        && safeEntries.first?.id == video.id, "GIF 索引或复制跟随了符号链接")
    return [
      "gif-silent-source-and-output", "gif-retry-preserves-source", "gif-mp4-coexistence",
      "gif-player-animation", "gif-native-reduced-motion-and-ax", "gif-atomic-save-and-dual-pasteboard", "gif-symlink-rejection",
    ]
  }
}
