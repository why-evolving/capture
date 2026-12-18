import AVFoundation
import AppKit
import CaptureCore
import SwiftUI
import UniformTypeIdentifiers

extension RecordingChecks {
  /// Generate a short demo from Capture's actual floating controls, never the desktop.
  static func gifControls(_ c: RecordingController, directory: URL, board: NSPasteboard)
    async throws -> [String]
  {
    let original = c.options
    defer { c.options = original }
    // Keep one live host across mode switches; separate renders can hide a stale layout.
    let host = NSHostingView(
      rootView: RecordingQuickControls(controller: c).background(CaptureTheme.chrome))
    let panel = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 660, height: c.quickPanelHeight),
      styleMask: [.borderless], backing: .buffered, defer: false)
    panel.isReleasedWhenClosed = false
    panel.appearance = NSAppearance(named: .aqua)
    panel.contentView = host
    panel.orderBack(nil)
    defer { panel.close() }
    var countdownAnchor: CGRect?
    var measurements = [String: [String: CGRect]]()
    func popups(_ view: NSView) -> [CapturePopup] {
      if let popup = view as? CapturePopup { return [popup] }
      return view.subviews.flatMap { popups($0) }
    }
    func render(_ name: String) async throws {
      panel.setContentSize(CGSize(width: 660, height: c.quickPanelHeight))
      try await Task.sleep(for: .milliseconds(180))
      try snapshot(panel, name: name, directory: directory)
      var frames = [String: CGRect]()
      for popup in popups(host) where !popup.isHiddenOrHasHiddenAncestor {
        var frame = popup.convert(popup.bounds, to: host)
        if !host.isFlipped { frame.origin.y = host.bounds.height - frame.maxY }
        frames[popup.toolTip ?? ""] = frame
      }
      guard let timer = frames["开始前倒计时"] else {
        throw DeveloperChecks.CheckFailure("录屏倒计时控件缺失：" + name)
      }
      let row = frames.filter { $0.key != "麦克风设备" }.values.sorted { $0.minX < $1.minX }
      try require(
        row.count == (c.options.isGIF ? 2 : 3)
          && row.allSatisfy { $0.height == 32 && abs($0.midY - timer.midY) <= 0.5 }
          && zip(row, row.dropFirst()).allSatisfy { $1.minX - $0.maxX >= 8 },
        "录屏下拉框不齐或间距过小：\(name) \(frames)")
      try require(
        timer.maxX == host.bounds.maxX - 16 && (countdownAnchor ?? timer) == timer,
        "录屏切换格式或展开设置时倒计时偏移：\(name) \(timer)")
      countdownAnchor = timer
      measurements[name] = frames
    }
    c.options.computerAudio = true
    c.options.microphone = true
    c.options.framesPerSecond = 60
    try await render("video-quick")
    c.quickMore = true
    try await render("video-more")
    c.selectFormat(.gif)
    var micQueries = 0
    try await RecordingAudioAccess(
      status: {
        micQueries += 1
        return .denied
      },
      request: {
        micQueries += 1
        return false
      }, validateDevice: { _ in micQueries += 1 }
    ).prepare(c.options)
    try require(micQueries == 0 && c.devices.isEmpty, "GIF 访问了麦克风")
    try await render("gif-quick")
    c.options.gifQuality = .clear
    c.options.gifLimit = 5
    try await render("gif-clear")
    panel.orderOut(nil)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(measurements).write(
      to: directory.appendingPathComponent("recording-controls-geometry.json"))
    guard let setup = NSApp.windows.first(where: { $0.title == "录制屏幕" && $0.isVisible }) else {
      throw DeveloperChecks.CheckFailure("录制设置窗口消失")
    }
    try snapshot(setup, name: "gif-setup-minimum", directory: directory)
    let draft = try RecordingFiles.create(root: c.root, options: c.options)
    let writer = try RecordingWriter(
      url: draft.url, size: CGSize(width: 660, height: 132), options: draft.options)
    let start = ContinuousClock.now
    func feed(_ name: String) throws {
      let time = CMClockGetTime(CMClockGetHostTimeClock()).seconds
      let sample = try toolbarFrame(directory.appendingPathComponent(name + ".png"), time: time)
      writer.queue.sync { writer.append(sample, source: .video) }
    }
    try feed("video-quick")
    c.monitor(RecordingEngine(writer: writer), entry: draft, token: UUID())
    try await Task.sleep(for: .milliseconds(1450))
    c.togglePause()
    try await Task.sleep(for: .milliseconds(400))
    let frozen = c.seconds
    try await Task.sleep(for: .milliseconds(400))
    try require(c.phase == .paused && frozen == c.seconds, "暂停时 GIF 仍在计时")
    let hud = try visibleHUD(for: c)
    try snapshot(hud, name: "gif-synthetic-paused", directory: directory)
    c.togglePause()
    try feed("gif-quick")
    try await Task.sleep(for: .milliseconds(1650))
    try snapshot(hud, name: "gif-synthetic-hud", directory: directory)
    try feed("gif-clear")
    for _ in 0..<100 {
      if c.phase == .completed && c.result?.id == draft.id { break }
      if c.phase == .configuring { throw DeveloperChecks.CheckFailure(c.error ?? "GIF 未完成") }
      try await Task.sleep(for: .milliseconds(80))
    }
    guard let clip = c.result, clip.id == draft.id, c.phase == .completed,
      start.duration(to: .now) >= .milliseconds(5750)
    else { throw DeveloperChecks.CheckFailure(c.error ?? "GIF 未按有效时间自动停止") }
    let info = try await Task.detached { try RecordingGIF.inspect(clip.url) }.value
    try require(info.duration == 5 && info.width == 660 && info.frameCount >= 3, "GIF 浮条示例编码失败")
    try RecordingFiles.copy(clip.url, to: directory.appendingPathComponent("Capture-GIF.gif"))
    c.selectFormat(.mp4)
    try require(
      c.options.microphone && c.options.computerAudio && c.options.captureFPS == 60, "视频参数丢失")
    c.showingRecent = true
    try await Task.sleep(for: .milliseconds(180))
    try require(c.recent.contains(where: { $0.id == clip.id && $0.completed }), "最近作品没有 GIF")
    try snapshot(setup, name: "gif-recent", directory: directory)
    await c.showResult(clip)
    try await Task.sleep(for: .milliseconds(300))
    guard let result = NSApp.windows.first(where: { $0.title == "GIF 已完成" && $0.isVisible }) else {
      throw DeveloperChecks.CheckFailure(c.error ?? "未显示 GIF 预览")
    }
    c.copyResult(clip, board: board)
    for _ in 0..<50 {
      if !c.fileBusy { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    try require(
      c.copyFeedback == "动图已复制" && c.resultInfo.contains("无声循环")
        && board.data(forType: .init(UTType.gif.identifier)) == (try Data(contentsOf: clip.url)),
      "动图复制错误或使用当前视频偏好覆盖了成品格式")
    try snapshot(result, name: "gif-result", directory: directory)
    result.setContentSize(CGSize(width: 620, height: 480))
    try await Task.sleep(for: .milliseconds(100))
    try snapshot(result, name: "gif-result-minimum", directory: directory)
    c.saveResult(clip)
    try await Task.sleep(for: .milliseconds(150))
    try require(
      c.savePanel?.allowedContentTypes == [.gif]
        && c.savePanel?.nameFieldStringValue.hasSuffix(".gif") == true,
      "GIF 另存为类型错误")
    c.savePanel?.cancel(nil)
    for _ in 0..<20 {
      if !c.fileBusy { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    try require(
      !c.fileBusy && FileManager.default.fileExists(atPath: clip.url.path), "取消另存后 GIF 丢失")
    c.selectFormat(.gif)
    let short = try RecordingFiles.create(root: c.root, options: c.options)
    let shortWriter = try RecordingWriter(
      url: short.url, size: CGSize(width: 160, height: 96), options: short.options)
    let initial = try frame(time: CMClockGetTime(CMClockGetHostTimeClock()).seconds, color: 0)
    shortWriter.queue.sync { shortWriter.append(initial, source: .video) }
    c.monitor(RecordingEngine(writer: shortWriter), entry: short, token: UUID())
    try await Task.sleep(for: .milliseconds(300))
    let final = try frame(time: CMClockGetTime(CMClockGetHostTimeClock()).seconds, color: 2)
    shortWriter.queue.sync { shortWriter.append(final, source: .video) }
    try await Task.sleep(for: .milliseconds(300))
    c.hotkey()
    for _ in 0..<60 {
      if c.result?.id == short.id { break }
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let early = c.result, early.id == short.id else {
      throw DeveloperChecks.CheckFailure(c.error ?? "提前停止未生成新作品")
    }
    let earlyInfo = try await RecordingFiles.inspect(early)
    try require(
      (0.5...1.5).contains(earlyInfo.duration) && earlyInfo.audioTracks == 0,
      "提前停止错误地延长到上限或产生音频")
    return [
      "recording-mode-control-alignment", "gif-hotkey-stop-short-clip", "gif-no-microphone-query",
      "gif-native-switch-preserves-video",
      "gif-synthetic-pause-autostop", "gif-bounded-duration", "gif-native-preview-copy-save-cancel",
    ]
  }

  private static func toolbarFrame(_ url: URL, time: Double) throws -> CMSampleBuffer {
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(
      nil, 660, 132, kCVPixelFormatType_32BGRA,
      [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    guard let buffer, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { throw DeveloperChecks.CheckFailure("浮条图像读取失败") }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let bits = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    guard
      let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: 660, height: 132,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bits)
    else { throw DeveloperChecks.CheckFailure("浮条视频画布创建失败") }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: 660, height: 132))
    return try videoSample(buffer, time: time)
  }
}
