import AppKit
import Carbon
import CoreMedia
import SwiftUI

/// One recording only. No keyboard event tap, local or global keyboard monitor, character lookup
/// or event history. While Command is down, poll only four known shortcut positions.
@MainActor final class RecordingDemo: ObservableObject {
  @Published private(set) var clicks = false
  @Published private(set) var shortcuts = false
  @Published private(set) var drawing: RecordingCue.Mark?
  @Published private(set) var showing = false
  @Published private(set) var issue: String?
  private weak var writer: RecordingWriter?
  private weak var controls: NSWindow?
  private var target: ScreenSelection?
  private var paused = false
  private var reduced = false
  private var monitor: Any?
  private var keys: Timer?
  private var refresh: Timer?
  private var previous: RecordingChord?
  private var panel: RecordingInkPanel?
  var drawingSurfaceForChecks: NSView? { panel?.ink }
  private var cues: [RecordingCue] = []
  private var lastMotion: Double = 0
  private var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
  var enabled: Bool { clicks || shortcuts }

  func chooseClicks(_ value: Bool) {
    clicks = value
    install()
  }

  func chooseShortcuts(_ value: Bool) {
    shortcuts = value && CGPreflightListenEventAccess()
    issue = value && !shortcuts ? "组合键提示需要输入监控权限，本次已关闭" : nil
    install()
  }

  func begin(writer: RecordingWriter?, target: ScreenSelection?, controls: NSWindow?, reduced: Bool)
  {
    self.writer = writer
    self.target = target
    self.controls = controls
    self.reduced = reduced
    paused = false
    install()
  }
  func pause(_ value: Bool) {
    paused = value
    if value { clear() }
    install()
  }
  func end() {
    removeListeners()
    writer = nil
    clear()
    target = nil
    controls = nil
    clicks = false
    shortcuts = false
    issue = nil
    panel?.close()
    panel = nil
  }
  func clear() {
    cancelDrawing()
    guard !cues.isEmpty else { return }
    cues = []
    publish(at: now)
  }
  func endHints() {
    chooseClicks(false)
    chooseShortcuts(false)
    cues.removeAll {
      if case .line = $0.shape { return false }
      return true
    }
    publish(at: now)
  }

  private func removeListeners() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    keys?.invalidate()
    keys = nil
    previous = nil
  }
  private func install() {
    removeListeners()
    guard writer != nil, target != nil, !paused else { return }
    if clicks {
      monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
        [weak self] _ in
        MainActor.assumeIsolated { self?.click(at: NSEvent.mouseLocation) }
      }
      if monitor == nil {
        clicks = false
        issue = "无法显示点击波纹，本次已关闭"
      }
    }
    if shortcuts {
      let timer = Timer(timeInterval: 1 / 40, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.pollShortcut() }
      }
      keys = timer
      RunLoop.main.add(timer, forMode: .common)
    }
  }
  static func chord(
    permission: Bool, secure: Bool, modifiers: NSEvent.ModifierFlags,
    pressed: (CGKeyCode) -> Bool
  ) -> RecordingChord? {
    let flags = modifiers.intersection([.command, .shift, .control, .option, .function])
    guard permission, !secure, flags == .command || flags == [.command, .shift] else { return nil }
    if pressed(CGKeyCode(kVK_ANSI_Z)) { return flags.contains(.shift) ? .redo : .undo }
    guard flags == .command else { return nil }
    if pressed(CGKeyCode(kVK_ANSI_C)) { return .copy }
    if pressed(CGKeyCode(kVK_ANSI_V)) { return .paste }
    if pressed(CGKeyCode(kVK_ANSI_S)) { return .save }
    return nil
  }
  private func pollShortcut() {
    guard shortcuts, !paused, !NSApp.isActive, drawing == nil,
      NSEvent.modifierFlags.contains(.command), !IsSecureEventInputEnabled(),
      let area = area(), area.contains(NSEvent.mouseLocation),
      controls?.frame.contains(NSEvent.mouseLocation) != true
    else {
      previous = nil
      return
    }
    guard CGPreflightListenEventAccess() else {
      chooseShortcuts(true)
      return
    }
    let label = Self.chord(permission: true, secure: false, modifiers: NSEvent.modifierFlags) {
      CGEventSource.keyState(.combinedSessionState, key: $0)
    }
    if let label, label != previous {
      cues.removeAll {
        if case .chord = $0.shape { return true }
        return false
      }
      add(.chord(label))
    }
    previous = label
  }

  /// Only geometry is consulted; no window names, document titles or application names.
  private func area() -> CGRect? {
    guard let target else { return nil }
    if let id = target.windowID {
      guard
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?
          .first,
        info[kCGWindowIsOnscreen as String] as? Bool == true,
        let bounds = info[kCGWindowBounds as String] as? [String: Any],
        let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
        let top = NSScreen.screens.first?.frame.maxY, frame.width > 0, frame.height > 0
      else { return nil }
      return CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height)
    }
    let r = target.rectangle
    return CGRect(
      x: target.screen.frame.minX + r.minX, y: target.screen.frame.maxY - r.maxY,
      width: r.width, height: r.height)
  }

  func click(at location: CGPoint) {
    guard clicks, !paused, drawing == nil, controls?.frame.contains(location) != true,
      let area = area(), area.contains(location)
    else { return }
    add(
      .click(
        CGPoint(
          x: (location.x - area.minX) / area.width,
          y: (area.maxY - location.y) / area.height), reduced: reduced))
  }
  func draw(_ mark: RecordingCue.Mark) {
    guard writer != nil, !paused, let area = area() else {
      issue = "录制区域不可用，无法标注"
      return
    }
    issue = nil
    drawing = mark
    let panel = surface(frame: area)
    panel.ink.tool = mark
    panel.ignoresMouseEvents = false
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(panel.ink)
    controls?.orderFrontRegardless()
    if target?.windowID != nil { startRefresh() }
  }
  func cancelDrawing() {
    drawing = nil
    panel?.ink.reset()
    panel?.ignoresMouseEvents = true
    if cues.isEmpty {
      stopRefresh()
      panel?.orderOut(nil)
    } else if panel?.isKeyWindow == true {
      panel?.resignKey()
    }
  }
  func add(_ shape: RecordingCue.Shape) {
    guard writer != nil, !paused else { return }
    let time = now
    cues = Array(cues.suffix(7)) + [RecordingCue(shape: shape, born: time)]
    publish(at: time)
    if !cues.isEmpty { startRefresh() }
  }
  private func stopRefresh() {
    refresh?.invalidate()
    refresh = nil
  }
  private func startRefresh() {
    guard refresh == nil else { return }
    let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    refresh = timer
    RunLoop.main.add(timer, forMode: .common)
  }
  private func tick() {
    let time = now
    let count = cues.count
    cues.removeAll { $0.end <= time }
    let motion = cues.contains {
      if case .click(_, false) = $0.shape { return true }
      return false
    }
    if count != cues.count || (motion && time - lastMotion >= 1 / 18) {
      publish(at: time)
    } else if target?.windowID != nil, let panel, time - lastMotion > 0.15 {
      lastMotion = time
      guard let frame = area() else {
        clear()
        return
      }
      if panel.frame != frame {
        // Stop the gesture rather than mapping half of a line from a stale coordinate space.
        if drawing != nil { cancelDrawing() }
        panel.setFrame(frame, display: true)
      }
    }
  }
  private func publish(at time: Double) {
    lastMotion = time
    if cues.isEmpty {
      if drawing == nil {
        stopRefresh()
        panel?.orderOut(nil)
      }
    } else if let frame = area() {
      surface(frame: frame).orderFrontRegardless()
    } else {
      clear()
      return
    }
    if showing != !cues.isEmpty { showing = !cues.isEmpty }
    panel?.ink.cues = cues
    panel?.ink.needsDisplay = true
    writer?.display(cues, at: time)
  }

  private func surface(frame: CGRect) -> RecordingInkPanel {
    if let panel {
      if panel.frame != frame { panel.setFrame(frame, display: true) }
      return panel
    }
    let ink = RecordingInkPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    ink.isOpaque = false
    ink.isReleasedWhenClosed = false
    ink.backgroundColor = .clear
    ink.hasShadow = false
    ink.level = .floating
    ink.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    ink.hidesOnDeactivate = false
    ink.ignoresMouseEvents = true
    ink.ink.owner = self
    ink.contentView = ink.ink
    ink.setFrame(frame, display: false)
    panel = ink
    return ink
  }
}

private final class RecordingInkPanel: NSPanel {
  let ink = RecordingInkView()
  override var canBecomeKey: Bool { !ignoresMouseEvents }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    frameRect
  }
}

private final class RecordingInkView: NSView {
  weak var owner: RecordingDemo?
  var tool: RecordingCue.Mark? { didSet { window?.invalidateCursorRects(for: self) } }
  var cues: [RecordingCue] = []
  private var start: CGPoint?
  private var finish: CGPoint?
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override func resetCursorRects() {
    if tool != nil { addCursorRect(bounds, cursor: .crosshair) }
  }
  func reset() {
    tool = nil
    start = nil
    finish = nil
    needsDisplay = true
  }
  private func point(_ event: NSEvent) -> CGPoint {
    let p = convert(event.locationInWindow, from: nil)
    return CGPoint(x: min(1, max(0, p.x / bounds.width)), y: min(1, max(0, p.y / bounds.height)))
  }
  override func mouseDown(with event: NSEvent) {
    start = point(event)
    finish = nil
  }
  override func mouseDragged(with event: NSEvent) {
    finish = point(event)
    needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    let end = point(event)
    if let tool, let start,
      hypot((start.x - end.x) * bounds.width, (start.y - end.y) * bounds.height) >= 4
    {
      owner?.add(.line(tool, start, end))
    }
    owner?.cancelDrawing()
  }
  override func cancelOperation(_ sender: Any?) { owner?.cancelDrawing() }
  override func rightMouseDown(with event: NSEvent) { owner?.cancelDrawing() }
  override func draw(_ dirtyRect: NSRect) {
    guard let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.clear(bounds)
    let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
    for cue in cues { cue.draw(in: ctx, size: bounds.size, now: now) }
    if let tool, let start, let finish {
      RecordingCue(shape: .line(tool, start, finish), born: now).draw(
        in: ctx, size: bounds.size, now: now)
    }
  }
}

struct RecordingDemoMenu: View {
  @ObservedObject var demo: RecordingDemo
  var live = false
  var body: some View {
    Menu {
      if live {
        Button {
          demo.draw(.arrow)
        } label: {
          Label("画箭头", systemImage: "arrow.up.right")
        }
        Button {
          demo.draw(.box)
        } label: {
          Label("画方框", systemImage: "rectangle")
        }
        Button("清除当前提示") { demo.clear() }.disabled(!demo.showing)
        Divider()
      }
      Text("仅本次录制 · 提示会写入成品")
      Toggle("点击波纹", isOn: Binding(get: { demo.clicks }, set: demo.chooseClicks))
      Toggle("组合键提示", isOn: Binding(get: { demo.shortcuts }, set: demo.chooseShortcuts))
      Text("仅 ⌘C、⌘V、⌘S、⌘Z、⇧⌘Z")
      if let issue = demo.issue { Text(issue) }
      if live && demo.enabled { Button("停止操作提示") { demo.endHints() } }
    } label: {
      HStack(spacing: 4) {
        Image(
          systemName: demo.issue != nil
            ? "exclamationmark.circle"
            : live ? "pencil.tip" : "cursorarrow.rays")
        if !live { Text(demo.issue == nil ? "演示" : "需权限") }
        if !live { Image(systemName: "chevron.down").font(.system(size: 9)) }
      }
      .foregroundStyle(
        demo.issue != nil ? Color.orange : demo.enabled ? CaptureTheme.accentText : .primary
      )
      .frame(width: live ? 32 : 80, height: 28)
      .background(
        demo.enabled ? CaptureTheme.accent.opacity(0.11) : Color.primary.opacity(0.05),
        in: RoundedRectangle(cornerRadius: 7)
      )
      .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(demo.issue ?? (live ? "临时标注与演示提示" : "点击波纹与组合键提示，仅本次录制"))
    .accessibilityLabel(live ? "临时标注与演示提示" : "演示提示")
    .accessibilityValue(demo.issue ?? (demo.enabled ? "已开启" : "已关闭"))
  }
}

struct RecordingDrawingButton: View {
  @ObservedObject var demo: RecordingDemo
  var body: some View {
    if demo.drawing != nil {
      Button {
        demo.cancelDrawing()
      } label: {
        Image(systemName: "xmark").frame(width: 12)
      }.accessibilityLabel("取消当前标注").help("取消当前标注（Esc）")
    } else {
      RecordingDemoMenu(demo: demo, live: true)
    }
  }
}
