@preconcurrency import AVFoundation
import AppKit
import CaptureCore
import Carbon
import ImageIO
import SwiftUI

@MainActor extension RecordingChecks {
  static func recordingFlow(store: AppStore, directory: URL) async throws -> [String] {
    let root = directory.appendingPathComponent("recording-flow", isDirectory: true)
    let sample = try await dualMeter(store: store, directory: directory, root: root)
    let info = try await RecordingFiles.inspect(sample.source)
    let original = try Data(contentsOf: sample.source.url)
    guard var clip = RecordingClip(duration: info.duration) else {
      throw DeveloperChecks.CheckFailure("剪辑源时长不可读")
    }
    clip.move(starting: true, to: 0.43)
    clip.move(starting: false, to: 2.73)
    let movie = try await RecordingFiles.exportClip(clip, from: sample.source, root: root)
    let details = try await RecordingFiles.inspect(movie)
    let frames = try await inspectVideo(movie.url)
    let tone = try await spectrum(movie.url)
    try require(
      movie.id != sample.source.id && details.size == info.size
        && abs(details.duration - clip.length) <= 0.05 && details.audioTracks == 1,
      "裁剪副本未保留尺寸、时长或音轨")
    try require(
      frames.green == 0 && frames.red > 0 && frames.blue > 0 && frames.total > 20
        && tone[0] > 0.025 && tone[1] > 0.025, "裁剪选段带入首尾画面或丢失两路声音：\(frames), \(tone)")
    clip.format = .gif
    clip.profile = .clear
    let gif = try await RecordingFiles.exportClip(clip, from: sample.source, root: root)
    let animation = try await RecordingFiles.inspect(gif)
    guard let source = CGImageSourceCreateWithURL(gif.url as CFURL, nil),
      let first = CGImageSourceCreateImageAtIndex(source, 0, nil),
      let last = CGImageSourceCreateImageAtIndex(source, CGImageSourceGetCount(source) - 1, nil)
    else { throw DeveloperChecks.CheckFailure("选段转 GIF 首尾不可读") }
    let a = pixel(first)
    let b = pixel(last)
    try require(
      gif.options.isGIF && !gif.options.microphone && !gif.options.computerAudio
        && animation.audioTracks == 0 && animation.size == info.size
        && abs(animation.duration - clip.length) <= 0.02 && a.red > 180 && b.blue > 180,
      "GIF 截取的范围、首尾或静音状态不符")
    try require(try Data(contentsOf: sample.source.url) == original, "剪辑/转 GIF 改动原片")
    let issued = try RecordingFiles.entries(root: root)
    try require(
      issued.count == 3 && issued.allSatisfy(\.completed)
        && issued.filter(\.isClip).count == 2
        && issued.contains(where: { $0.id == sample.source.id && !$0.isClip }),
      "副本重启后无法恢复或未区分原片")
    let task = Task { try await RecordingFiles.exportClip(clip, from: sample.source, root: root) }
    task.cancel()
    do {
      _ = try await task.value
      throw DeveloperChecks.CheckFailure("取消后仍然生成副本")
    } catch is CancellationError {}
    var refused = false
    do { _ = try await RecordingFiles.exportClip(clip, from: sample.source, root: directory) } catch
    { refused = true }
    try require(
      refused && (try RecordingFiles.entries(root: root)).count == issued.count,
      "导出越界路径未拒绝或取消产生残留")
    do {
      _ = try await RecordingFiles.exportClip(clip, from: sample.source, root: root, availableBytes: { _ in 0 })
      throw DeveloperChecks.CheckFailure("存储不足时仍然生成了副本")
    } catch let error as RecordingError {
      try require(error.localizedDescription.contains("512 MB"), "存储不足没有明确反馈")
    }
    try require(try RecordingFiles.entries(root: root) == issued, "存储不足时已有成品发生变化")
    let overlay = try await demonstration(root: root, directory: directory)
    try await clipPanel(
      store: store, directory: directory, root: root, source: sample.source, clip: clip)
    let report: [String: Any] = [
      "mp4": movie.id.uuidString, "gif": gif.id.uuidString, "original": sample.source.id.uuidString,
      "range": [clip.start, clip.end], "mp4Duration": details.duration,
      "gifDuration": animation.duration,
      "mp4Frames": frames.total, "outsideFrames": frames.green,
      "gifFrameCount": CGImageSourceGetCount(source),
      "audio440_880_2200Hz": sample.measurements, "overlay": overlay,
      "realMicrophone": false, "keyboardListener": false,
    ]
    try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted])
      .write(to: directory.appendingPathComponent("recording-flow.json"))
    return [
      "recording-clip-copy-mp4", "recording-clip-silent-gif", "recording-clip-cancel-bounds",
      "recording-dual-meter-mute", "recording-safe-demo-overlay", "recording-clip-panel-layout",
    ]
  }

  private static func dualMeter(store: AppStore, directory: URL, root: URL) async throws
    -> (source: RecordingEntry, measurements: [[Double]])
  {
    var options = RecordingOptions()
    options.computerAudio = true
    options.microphone = true
    let entry = try RecordingFiles.create(root: root, options: options)
    let writer = try RecordingWriter(
      url: entry.url, size: CGSize(width: 160, height: 96), options: options)
    let c = RecordingController(store: store, root: root)
    defer { c.shutdown() }
    let origin = CMClockGetTime(CMClockGetHostTimeClock()).seconds
    c.monitor(RecordingEngine(writer: writer), entry: entry, token: UUID())
    for i in 0..<96 {
      let t = origin + Double(i) / 30
      if i == 24 { c.signals.toggle(.computer) }
      if i == 48 {
        c.signals.toggle(.computer)
        c.signals.toggle(.microphone)
      }
      if i == 72 { c.signals.toggle(.microphone) }
      let v = try frame(time: t, color: i < 9 || i > 86 ? 1 : i < 48 ? 0 : 2)
      let a = try tone(time: t, frequency: 440)
      let b = try tone(time: t, frequency: 880)
      writer.queue.sync {
        writer.append(v, source: .video)
        writer.append(a, source: .computer)
        writer.append(b, source: .microphone)
      }
      if i == 35 {
        let values = await writer.meters(at: t)
        try require(
          values[.computer]?.muted == true && values[.computer]?.level == nil
            && (values[.microphone]?.level ?? 0) > 0, "两路信号未独立显示")
        try await Task.sleep(for: .milliseconds(180))
        try snapshot(visibleHUD(for: c), name: "recording-meter-muted", directory: directory)
      }
      try await Task.sleep(for: .milliseconds(3))
    }
    let valid = await writer.meters(at: origin + 3.2)
    let expired = await writer.meters(at: origin + 4.3)
    try require(
      (valid[.computer]?.level ?? 0) > 0 && (valid[.microphone]?.level ?? 0) > 0
        && expired[.computer]?.level == nil, "恢复声音后电平未恢复，或输入停止后仍有信号")
    c.shutdown()
    _ = try await writer.finish(at: origin + 3.2)
    let pc = try await spectrum(entry.url, window: 1.0..<1.45, trackIndex: 0)
    let mic = try await spectrum(entry.url, window: 1.85..<2.2, trackIndex: 1)
    let unmutedPC = try await spectrum(entry.url, window: 2.55..<3.05, trackIndex: 0)
    let unmutedMic = try await spectrum(entry.url, window: 2.55..<3.05, trackIndex: 1)
    try require(
      pc[0] < 0.008 && mic[1] < 0.008 && unmutedPC[0] > 0.03 && unmutedMic[1] > 0.03,
      "录制源片仍有已静音的音频，或重新开启后没有声音")
    let completed = try await RecordingFiles.finish(entry)
    let first = try await spectrum(completed.url, window: 1.0..<1.45)
    let second = try await spectrum(completed.url, window: 1.85..<2.2)
    let third = try await spectrum(completed.url, window: 2.55..<3.05)
    try require(
      first[0] < 0.01 && first[1] > 0.03 && second[0] > 0.03 && second[1] < 0.01
        && third[0] > 0.03 && third[1] > 0.03, "临时静音误伤另一音源或未恢复：\(first),\(second),\(third)")
    return (completed, [first, second, third])
  }

  private static func pixel(_ image: CGImage) -> (red: Int, blue: Int) {
    var bytes: [UInt8] = [0, 0, 0, 0]
    bytes.withUnsafeMutableBytes { data in
      let ctx = CGContext(
        data: data.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    }
    return (Int(bytes[0]), Int(bytes[2]))
  }

  private static func demonstration(root: URL, directory: URL) async throws -> [String: Any] {
    var keyChecks = 0
    for (permission, secure, flags): (Bool, Bool, NSEvent.ModifierFlags) in [
      (false, false, .command), (true, true, .command), (true, false, []), (true, false, .option),
    ] {
      let text = RecordingDemo.chord(permission: permission, secure: secure, modifiers: flags) {
        _ in
        keyChecks += 1
        return true
      }
      try require(text == nil && keyChecks == 0, "关闭、普通输入或安全输入读取了键态")
    }
    try require(
      RecordingDemo.chord(
        permission: true, secure: false, modifiers: .command,
        pressed: { $0 == CGKeyCode(kVK_ANSI_C) }) == .copy
        && RecordingDemo.chord(
          permission: true, secure: false, modifiers: .command,
          pressed: { $0 == CGKeyCode(kVK_ANSI_B) }) == nil,
      "组合键白名单过滤失效")

    var options = RecordingOptions()
    options.computerAudio = false
    let entry = try RecordingFiles.create(root: root, options: options)
    let writer = try RecordingWriter(
      url: entry.url, size: CGSize(width: 160, height: 96), options: options)
    try drawingGesture(writer: writer)
    let blank = try frame(time: 100, color: 0)
    let last = try frame(time: 119, color: 2)
    let marks: [RecordingCue] = [
      .init(shape: .line(.arrow, .init(x: 0.15, y: 0.55), .init(x: 0.7, y: 0.3)), born: 100.3),
      .init(shape: .line(.box, .init(x: 0.6, y: 0.15), .init(x: 0.86, y: 0.6)), born: 100.3),
      .init(shape: .chord(.copy), born: 100.3),
      .init(shape: .click(.init(x: 0.3, y: 0.25), reduced: true), born: 100.3),
    ]
    writer.queue.sync { writer.append(blank, source: .video) }
    writer.display(marks, at: 100.35)
    writer.display([], at: 100.74)
    writer.display(marks, at: 101)
    writer.pause(at: 101.15)
    writer.resume(at: 101.65)
    writer.queue.sync { writer.append(last, source: .video) }
    _ = try await writer.finish(at: 120)
    let completed = try await RecordingFiles.finish(entry)
    let info = try await RecordingFiles.inspect(completed)
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: completed.url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    var markedPixels: [Int] = []
    for (i, t) in [0.1, 0.52, 0.9, 1.4].enumerated() {
      let image = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
      if i == 1 {
        try StyleCompositor.encode(image).write(
          to: directory.appendingPathComponent("recording-demo-frame.png"))
      }
      let n = image.width * image.height * 4
      var bytes = [UInt8](repeating: 0, count: n)
      bytes.withUnsafeMutableBytes { data in
        let ctx = CGContext(
          data: data.baseAddress, width: image.width, height: image.height,
          bitsPerComponent: 8, bytesPerRow: image.width * 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      }
      markedPixels.append(stride(from: 2, to: n, by: 4).filter { bytes[$0] > 120 }.count)
    }
    try require(
      markedPixels[0] == 0 && markedPixels[1] > 120 && markedPixels[2] == 0
        && markedPixels[3] == 0, "静态画面未写入标记或清除及暂停后有残影：\(markedPixels)")
    guard var clip = RecordingClip(duration: info.duration) else {
      throw DeveloperChecks.CheckFailure("稀疏视频不可用")
    }
    clip.format = .gif
    try require(clip.needsShorterGIF && !clip.isValid(for: info.duration), "超长 GIF 未阻止")
    clip.move(starting: true, to: 5.1)
    clip.move(starting: false, to: 6.8)
    let gif = try await RecordingFiles.exportClip(clip, from: completed, root: root)
    guard let sparse = CGImageSourceCreateWithURL(gif.url as CFURL, nil),
      let frame = CGImageSourceCreateImageAtIndex(sparse, 0, nil), pixel(frame).red > 185
    else { throw DeveloperChecks.CheckFailure("稀疏视频的中段静帧未保留") }
    return [
      "markPixels": markedPixels, "sparseGIF": gif.id.uuidString, "sourceSeconds": info.duration,
    ]
  }

  /// Local events on Capture's own overlay; no global input monitor or live capture is enabled.
  private static func drawingGesture(writer: RecordingWriter) throws {
    guard let screen = NSScreen.main,
      let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value
    else { throw DeveloperChecks.CheckBlocked("标注控件验证需要可用屏幕") }
    let target = ScreenSelection(
      displayID: id, rectangle: .init(x: 70, y: 70, width: 400, height: 240),
      scale: screen.backingScaleFactor, screen: screen)
    let demo = RecordingDemo()
    demo.begin(writer: writer, target: target, controls: nil, reduced: true)
    defer { demo.end() }
    try require(!demo.enabled && !demo.showing, "演示提示默认启用")
    for tool in [RecordingCue.Mark.arrow, .box] {
      demo.draw(tool)
      guard let view = demo.drawingSurfaceForChecks, let window = view.window else {
        throw DeveloperChecks.CheckFailure("画笔没有打开临时交互层")
      }
      try require(
        !window.ignoresMouseEvents && view.bounds.size == target.rectangle.size,
        "临时画布错误拦截或映射错误")
      for (type, point) in [
        (NSEvent.EventType.leftMouseDown, CGPoint(x: 35, y: 80)),
        (.leftMouseDragged, CGPoint(x: 370, y: 175)), (.leftMouseUp, CGPoint(x: 370, y: 175)),
      ] {
        guard
          let event = NSEvent.mouseEvent(
            with: type, location: view.convert(point, to: nil),
            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw DeveloperChecks.CheckFailure("无法生成本地绘制事件") }
        window.sendEvent(event)
      }
      try require(
        demo.showing && demo.drawing == nil && window.ignoresMouseEvents,
        "单次标注后未释放鼠标事件")
      demo.clear()
      try require(!demo.showing && !window.isVisible, "清除后仍有覆盖窗口")
      demo.draw(tool)
      demo.pause(true)
      try require(!window.isVisible && window.ignoresMouseEvents, "暂停时标注层未收回")
      demo.pause(false)
    }
  }

  private static func clipPanel(
    store: AppStore, directory: URL, root: URL,
    source: RecordingEntry, clip: RecordingClip
  ) async throws {
    let c = RecordingController(store: store, root: root)
    defer { c.shutdown() }
    await c.showResult(source)
    guard
      let window = NSApp.windows.first(where: {
        $0.isVisible
          && ($0.contentView as? NSHostingView<RecordingResultView>)?.rootView.controller === c
      })
    else { throw DeveloperChecks.CheckFailure("录制结果预览未打开") }
    guard let host = window.contentView as? NSHostingView<RecordingResultView> else {
      throw DeveloperChecks.CheckFailure("原片界面未加载")
    }
    // No active screen reader is required: request SwiftUI's AX tree on this owned fixture only.
    let accessible = NSHostingView(rootView: host.rootView.environment(\.accessibilityEnabled, true))
    window.contentView = accessible
    window.setContentSize(CGSize(width: 620, height: 480))
    func press(_ label: String) async throws {
      func button() -> AnyObject? {
        accessible.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return (accessible.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
          $0.accessibilityRole?() == .button && $0.isAccessibilityEnabled?() == true
            && ($0.accessibilityTitle?() == label || $0.accessibilityLabel?() == label)
        }
      }
      for _ in 0..<40 {
        if button()?.accessibilityPerformPress?() == true {
          try await Task.sleep(for: .milliseconds(120))
          return
        }
        try await Task.sleep(for: .milliseconds(30))
      }
      throw DeveloperChecks.CheckFailure("剪辑区无法通过辅助功能执行“" + label + "”")
    }
    try await press("剪辑")
    try require(c.editingClip != nil, "剪辑没有从原片打开")
    try await Task.sleep(for: .milliseconds(320))
    try snapshot(window, name: "recording-clip-minimum", directory: directory)
    try await press("返回原片")
    try require(c.editingClip == nil, "剪辑区返回按钮未恢复原片")
    c.beginClip(source)
    c.editingClip = clip
    window.appearance = NSAppearance(named: .darkAqua)
    try await Task.sleep(for: .milliseconds(320))
    try snapshot(window, name: "recording-clip-gif-dark", directory: directory)
    var stale = clip
    stale.reset()
    c.exportClip(stale, from: source)
    try require(!c.fileBusy, "过期的范围触发了导出")
    c.exportClip(clip, from: source)
    c.exportClip(clip, from: source)
    try require(c.fileBusy, "生成时没有锁定重复操作")
    c.cancelClip()
    for _ in 0..<75 where c.fileBusy { try await Task.sleep(for: .milliseconds(20)) }
    try require(c.editingClip != nil && c.result == source && !c.fileBusy, "取消后没有恢复原片和剪辑区")
    c.cancelClip()
    try require(c.editingClip == nil, "无法返回原片")
    let player = RecordingClipPreview()
    player.open(source.url, clip: clip)
    player.position(clip, play: true)
    for _ in 0..<75 where !player.playing && !player.failed {
      try await Task.sleep(for: .milliseconds(20))
    }
    let t = player.player.currentTime().seconds
    try require(
      player.player.isMuted && player.playing && t >= clip.start - 0.05 && t <= clip.end
        && abs((player.player.currentItem?.forwardPlaybackEndTime.seconds ?? 0) - clip.end) < 0.001,
      "选段预览越界、未静音或没有播放")
    player.close()
  }

  static func handoff(store: AppStore, directory: URL) async throws {
    guard CGPreflightScreenCaptureAccess(),
      (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool
        != true,
      let screen = NSScreen.main,
      let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
        .uint32Value
    else { throw DeveloperChecks.CheckBlocked("截图转录需要解锁并授权屏幕录制。") }
    let c = RecordingController(
      store: store, root: directory.appendingPathComponent("handoff-tests"))
    defer { c.shutdown() }
    let own = try await QuickRecordingChecks.prepareSample(c)
    defer { own.close() }
    var preferences = RecordingOptions()
    preferences.scope = .display
    preferences.countdown = 0
    preferences.computerAudio = false
    c.options = preferences
    var source = ScreenSelection(
      displayID: id, rectangle: CGRect(x: 70, y: 70, width: 400, height: 240),
      scale: screen.backingScaleFactor, screen: screen, windowID: 900001)
    var calls = 0
    source.marks = [Annotation(kind: .redact, start: .init(0, 0), end: .init(0.2, 0.2))]
    try require(
      !c.beginFromSelection(source, format: .gif) { calls += 1 },
      "带遮挡的截图允许直接转录")
    source.marks = []
    let missing = ScreenSelection(displayID: kCGNullDirectDisplay, rectangle: source.rectangle,
      scale: source.scale, screen: screen)
    try require(!c.beginFromSelection(missing, format: .gif) { calls += 1 } && calls == 0,
      "显示器失效时仍接管截图或回调了被拒绝的请求")
    try require(c.beginFromSelection(source, format: .gif) { calls += 1 }, "有效选区没有交接")
    try require(!c.beginFromSelection(source, format: .mp4) { calls += 1 }, "录制准备允许重复接管")
    for _ in 0..<80 where !c.quickReady { try await Task.sleep(for: .milliseconds(20)) }
    guard let view = c.selectionViewsForChecks.first(where: { $0.ready }),
      let panel = NSApp.windows.first(where: {
        $0.isVisible
          && ($0.contentView as? NSHostingView<RecordingQuickControls>)?.rootView.controller === c
      })
    else { throw DeveloperChecks.CheckFailure("转录后未显示调整界面") }
    c.setQuickAdjustment(false)
    try require(
      c.phase == .selecting && c.effectiveAdjustment && view.adjustable
        && view.rectangle == source.rectangle && c.target?.windowID == nil
        && c.options.scope == .area
        && c.options.isGIF && store.preferences.recording == preferences,
      "交接继承了窗口、自动录制、改动偏好或丢失范围")
    try await Task.sleep(for: .milliseconds(100))
    try snapshot(panel, name: "recording-handoff", directory: directory)
    guard let panelWindow = view.window else {
      throw DeveloperChecks.CheckFailure("截图交接后没有可拖动的选区窗口")
    }
    func drag(_ a: CGPoint, _ b: CGPoint) throws {
      for (type, p) in [(NSEvent.EventType.leftMouseDown, a), (.leftMouseDragged, b), (.leftMouseUp, b)] {
        guard let event = NSEvent.mouseEvent(
          with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: 0,
          windowNumber: panelWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else { throw DeveloperChecks.CheckFailure("无法产生转录选区拖动事件") }
        panelWindow.sendEvent(event)
      }
    }
    try drag(CGPoint(x: 255, y: 165), CGPoint(x: 275, y: 170))
    try drag(CGPoint(x: 490, y: 315), CGPoint(x: 518, y: 336))
    try require(view.rectangle == CGRect(x: 90, y: 75, width: 428, height: 261) && c.quickReady
      && c.phase == .selecting, "转录后无法移动或缩放原选区，或松手直接录制")
    c.selectFormat(.mp4)
    c.setQuickOption(\.computerAudio, true)
    c.chooseQuickScope(.display)
    try require(c.phase == .selecting && c.effectiveAdjustment && calls == 0, "调整期间全屏触发实录")
    c.hotkey()
    c.cancelPreparation()
    try require(
      calls == 1 && c.options == preferences && store.preferences.recording == preferences
        && !c.fromScreenshot && !c.isBusy && c.selectionViewsForChecks.isEmpty, "取消重入或污染下次录屏")
    c.selectionContext = { throw CaptureFailure.displayUnavailable }
    try require(c.beginFromSelection(source, format: .mp4) { calls += 1 }, "第二次转录没有进入准备")
    for _ in 0..<50 where c.isBusy { try await Task.sleep(for: .milliseconds(20)) }
    try require(calls == 2 && !c.fromScreenshot && !c.isBusy && !c.hasSetupWindow
      && c.options == preferences && store.preferences.recording == preferences,
      "准备过程中冻结失败后没有交还静态截图或改动了默认值")
  }
}
