import AppKit
import CaptureCore
import SwiftUI

@MainActor
enum RecordingGIFPlayerChecks {
  private final class MotionInput: ObservableObject {
    @Published var reduced = true
  }

  /// Drive the same input that RecordingResultView reads from the read-only
  /// accessibilityReduceMotion environment, without modifying OS preferences.
  private struct Fixture: View {
    let url: URL
    let store: AppStore
    let playback: RecordingGIFPlayback
    @ObservedObject var motion: MotionInput
    var body: some View {
      VStack {
        RecordingGIFPlayer(url: url, store: store, systemReduceMotion: motion.reduced, playback: playback)
        RecordingGIFTransport(playback: playback)
      }.frame(width: 300, height: 180).buttonStyle(CaptureActionStyle())
        .environment(\.accessibilityEnabled, true)
    }
  }

  /// The generated test clip changes colour halfway through its one-second loop.
  static func run(url: URL) async throws {
    let playback = RecordingGIFPlayback()
    defer { playback.close() }
    func wait(_ message: String, until condition: () -> Bool) async throws {
      for _ in 0..<120 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(16))
      }
      throw DeveloperChecks.CheckFailure(message)
    }
    func centerColor() -> [UInt8] {
      guard let image = playback.image,
        let context = CGContext(
          data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
          space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        let pixel = context.data?.assumingMemoryBound(to: UInt8.self)
      else { return [] }
      context.draw(
        image,
        in: CGRect(
          x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
      return Array(UnsafeBufferPointer(start: pixel, count: 3))
    }

    playback.open(url, autoplay: false)
    try await wait("减少动态效果时没有载入 GIF 首帧") { playback.image != nil }
    let first = centerColor()
    guard !playback.playing, !first.isEmpty else {
      throw DeveloperChecks.CheckFailure("GIF 首帧预览错误")
    }
    func colorDistance() -> Int {
      // Ignore minor per-frame H.264/quantization differences in the synthetic red and blue fills.
      zip(first, centerColor()).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
    }
    playback.toggle()
    try await wait("GIF 播放没有切换颜色") { playback.playing && colorDistance() > 150 }
    playback.toggle()
    let paused = playback.image
    try await Task.sleep(for: .milliseconds(600))
    guard !playback.playing, paused != nil, paused === playback.image else {
      throw DeveloperChecks.CheckFailure("暂停时 GIF 仍在播放")
    }
    playback.toggle()
    try await wait("GIF 继续播放未循环回首帧") { playback.playing && colorDistance() < 30 }
    playback.close()
    guard playback.image == nil, !playback.playing else {
      throw DeveloperChecks.CheckFailure("GIF 预览关闭未释放画面")
    }

    // This generated session belongs to GIFFileChecks and is removed on exit.
    let store = AppStore(url: url.deletingLastPathComponent().appendingPathComponent("motion.json"))
    let motion = MotionInput()
    let host = NSHostingView(rootView: Fixture(url: url, store: store, playback: playback, motion: motion))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 180),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.orderOut(nil); window.close() }
    // SwiftUI exposes AccessibilityNode objects via the AppKit selectors;
    // the nodes need not conform to NSAccessibilityProtocol themselves.
    func button(_ name: String) -> AnyObject? {
      host.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      return (host.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
        $0.accessibilityRole?() == .button && $0.isAccessibilityEnabled?() == true
          && ($0.accessibilityTitle?() == name || $0.accessibilityLabel?() == name)
      }
    }
    func press(_ name: String) async throws {
      try await wait("未找到可访问按钮：\(name)") { button(name) != nil }
      guard button(name)?.accessibilityPerformPress?() == true else {
        throw DeveloperChecks.CheckFailure("无法通过可访问操作按下：\(name)")
      }
    }
    func staticPreview(_ context: String) async throws {
      try await wait("\(context)：没有停在 GIF 首帧") {
        !playback.playing && playback.image != nil && colorDistance() < 30
      }
      let still = playback.image
      try await Task.sleep(for: .milliseconds(600))
      guard !playback.playing, playback.image === still else {
        throw DeveloperChecks.CheckFailure("\(context)：动图意外开始播放")
      }
    }
    try await staticPreview("系统减少动态效果")
    try await wait("未找到动图预览的可访问名称") {
      (host.accessibilityChildren() ?? []).contains {
        let node = $0 as AnyObject
        return node.accessibilityRole?() == .image && node.accessibilityLabel?() == "GIF 动图预览"
      }
    }
    try await press("播放动图")
    try await wait("可访问播放后没有切换颜色") { playback.playing && colorDistance() > 150 }
    try await press("暂停动图")
    try await wait("可访问暂停没有生效") { !playback.playing }
    motion.reduced = false
    try await Task.sleep(for: .milliseconds(100))
    guard !playback.playing else { throw DeveloperChecks.CheckFailure("关闭减少动态效果覆盖了手动暂停") }
    try await press("播放动图")
    try await wait("没有播放到第二种颜色") { playback.playing && colorDistance() > 150 }
    store.update {
      var settings = PresentationOptions()
      settings.reduceMotion = true
      $0.presentation = settings
    }
    try await staticPreview("动态开启应用减少动态效果")
    try await press("播放动图")
    try await wait("应用减少动态效果下无法手动播放") { playback.playing && colorDistance() > 150 }
    motion.reduced = true
    try await staticPreview("动态开启系统减少动态效果")
  }
}
