import AppKit
import CaptureCore

enum InkTarget: Equatable {
  case object(UUID)
  case pen(SelectionInk.Tool)
}
struct InkAppearance: Equatable {
  let target: InkTarget, name: String, color: CaptureCore.RGBColor, width: Double
  var widthLabel: String { width.formatted(.number.precision(.fractionLength(0...1))) + " pt" }
}
enum InkChange {
  case color(CaptureCore.RGBColor)
  case width(Double)
}

final class InkWidthSlider: CaptureNativeSlider {
  override func keyDown(with event: NSEvent) {
    guard (123...126).contains(event.keyCode),
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty
    else {
      super.keyDown(with: event)
      return
    }
    let direction = [124, 126].contains(event.keyCode) ? 0.5 : -0.5
    doubleValue = min(maxValue, max(minValue, doubleValue + direction))
    sendAction(action, to: target)
  }
}

/// Child views of the frozen panel: neither a second key window nor a system color-panel session.
final class InkAppearancePanel: NSView, NSTextFieldDelegate {
  static let palette = [
    ("朱红", "CE4138"), ("蓝色", "365BDD"), ("墨色", "233239"), ("松绿", "287557"), ("白色", "FFFFFF"),
  ]
  static let weights = [2.0, 3, 5]
  let chip = CapturePanelButton(caption: "", target: nil, action: nil)
  let titleLabel = NSTextField(labelWithString: ""), widthLabel = NSTextField(labelWithString: "")
  let hex = CapturePanelField(input: "")
  let slider = InkWidthSlider(
    settingValue: 3, minValue: 1, maxValue: 12, target: nil, action: nil)
  let apply = CapturePanelButton(caption: "应用", target: nil, action: nil)
  let close = CapturePanelButton(
    symbol: NSImage(systemSymbolName: "xmark", accessibilityDescription: "收起属性")!, target: nil,
    action: nil)
  private let errorLabel = NSTextField(labelWithString: "请输入六位 HEX，例如 #365BDD")
  private(set) var colors = [NSButton](), widths = [NSButton]()
  var value: InkAppearance?
  var onChange: ((InkTarget, InkChange) -> Void)?
  var onClose: (() -> Void)?
  override var isFlipped: Bool { true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
  override func mouseDown(with event: NSEvent) {}
  init() {
    super.init(frame: NSRect(x: 0, y: 0, width: 248, height: 183))
    wantsLayer = true
    layer?.cornerRadius = 12
    layer?.borderWidth = 1
    updateColors()
    isHidden = true
    chip.isHidden = true
    chip.bezelStyle = .rounded
    chip.focusRingType = .default
    func put(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) {
      v.frame = CGRect(x: x, y: y, width: w, height: h)
      addSubview(v)
    }
    func caption(_ s: String, _ y: CGFloat) {
      let l = NSTextField(labelWithString: s)
      l.font = .systemFont(ofSize: 12)
      l.textColor = .secondaryLabelColor
      put(l, 12, y, 62, 18)
    }
    titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    put(titleLabel, 12, 12, 188, 21)
    close.target = self
    close.action = #selector(dismiss)
    put(close, 208, 6, 30, 28)
    caption("颜色", 47)
    caption("自定义", 82)
    caption("线宽", 122)
    for (i, p) in Self.palette.enumerated() {
      let b = CapturePanelButton(caption: "", target: self, action: #selector(pick(_:)))
      b.tag = i
      b.imagePosition = .imageOnly
      b.setAccessibilityLabel(p.0)
      b.toolTip = p.0
      put(b, CGFloat(69 + i * 34), 39, 30, 30)
      colors.append(b)
    }
    hex.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    hex.setAccessibilityLabel("自定义标注颜色 HEX")
    hex.delegate = self
    put(hex, 70, 75, 111, 30)
    apply.target = self
    apply.action = #selector(commitHex)
    put(apply, 188, 75, 49, 30)
    errorLabel.font = .systemFont(ofSize: 10)
    errorLabel.textColor = .systemRed
    put(errorLabel, 72, 106, 170, 14)
    errorLabel.isHidden = true
    widthLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    widthLabel.alignment = .right
    put(widthLabel, 166, 122, 70, 18)
    for (i, w) in Self.weights.enumerated() {
      let b = CapturePanelButton(caption: "", target: self, action: #selector(pickWidth(_:)))
      b.tag = i
      b.toolTip = "\(Int(w)) pt"
      b.setAccessibilityLabel("线宽 " + b.toolTip!)
      b.image = Self.sample(width: w, color: .labelColor, circle: false)
      b.imagePosition = .imageOnly
      put(b, CGFloat(12 + i * 33), 144, 30, 30)
      widths.append(b)
    }
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(slide)
    slider.setAccessibilityLabel("线宽（点）")
    slider.altIncrementValue = 0.5
    put(slider, 119, 143, 116, 30)
  }
  required init?(coder: NSCoder) { fatalError() }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }
  private func updateColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = CaptureTheme.chromeNS.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
    }
  }
  static func sample(width: CGFloat, color: NSColor, circle: Bool, checked: Bool = false) -> NSImage
  {
    let size = CGSize(width: circle ? 19 : 26, height: 20)
    return NSImage(size: size, flipped: false) { r in
      let path: NSBezierPath
      if circle {
        path = NSBezierPath(ovalIn: r.insetBy(dx: 2, dy: 2))
      } else {
        path = NSBezierPath(
          roundedRect: CGRect(x: 2, y: r.midY - width / 2, width: r.width - 4, height: width),
          xRadius: width / 2, yRadius: width / 2)
      }
      color.setFill()
      path.fill()
      NSColor.gray.withAlphaComponent(0.5).setStroke()
      path.lineWidth = 0.6
      path.stroke()
      if checked {
        let check = NSBezierPath()
        check.move(to: .init(x: 5.5, y: 10))
        check.line(to: .init(x: 8.5, y: 7))
        check.line(to: .init(x: 14, y: 13))
        (color.brightnessComponent > 0.9 && color.saturationComponent < 0.1
          ? NSColor.black : NSColor.white).setStroke()
        check.lineWidth = 1.6
        check.stroke()
      }
      return true
    }
  }
  func display(_ new: InkAppearance, forceHex: Bool = false) {
    let old = value
    value = new
    if old != new || forceHex {
      let c = NSColor(
        srgbRed: new.color.red, green: new.color.green, blue: new.color.blue, alpha: 1)
      chip.title = new.name + "   " + new.widthLabel + "  ⌄"
      chip.image = Self.sample(width: new.width, color: c, circle: false)
      chip.imagePosition = .imageLeft
      chip.setAccessibilityLabel("\(new.name)，#\(new.color.hex)，\(new.widthLabel)，调整外观")
      chip.toolTip = "调整" + new.name + "的颜色与线宽"
      titleLabel.stringValue = new.name + "的外观"
      widthLabel.stringValue = new.widthLabel
      slider.doubleValue = new.width
      if forceHex || old?.color != new.color || old?.target != new.target {
        hex.stringValue = "#" + new.color.hex
        errorLabel.isHidden = true
      }
      for (i, b) in colors.enumerated() {
        let p = CaptureCore.RGBColor(hex: Self.palette[i].1)
        let isOn = new.color == p
        b.image = Self.sample(
          width: 1, color: NSColor(srgbRed: p.red, green: p.green, blue: p.blue, alpha: 1),
          circle: true, checked: isOn)
        b.state = isOn ? .on : .off
        b.setAccessibilityValue(isOn ? "已选中" : "未选中")
      }
      for (i, b) in widths.enumerated() { b.state = new.width == Self.weights[i] ? .on : .off }
    }
  }
  @objc private func dismiss() { onClose?() }
  @objc private func pick(_ b: NSButton) {
    if let v = value {
      let c = CaptureCore.RGBColor(hex: Self.palette[b.tag].1)
      onChange?(v.target, .color(c))
      if let current = value { display(current, forceHex: true) }
    }
  }
  @objc private func pickWidth(_ b: NSButton) {
    if let v = value { onChange?(v.target, .width(Self.weights[b.tag])) }
  }
  @objc private func slide() {
    if let v = value {
      let w = (slider.doubleValue * 2).rounded() / 2
      slider.doubleValue = w
      onChange?(v.target, .width(w))
    }
  }
  @objc func commitHex() { _ = commitInput() }
  func commitInput() -> Bool {
    var s = (hex.currentEditor()?.string ?? hex.stringValue).trimmingCharacters(
      in: .whitespacesAndNewlines)
    if s.first == "#" { s.removeFirst() }
    guard s.utf8.count == 6,
      s.utf8.allSatisfy({
        (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
      })
    else {
      errorLabel.isHidden = false
      window?.makeFirstResponder(hex)
      return false
    }
    if let v = value {
      onChange?(v.target, .color(CaptureCore.RGBColor(hex: s)))
      if let current = value { display(current, forceHex: true) }
    }
    return true
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.insertNewline(_:)) {
      commitHex()
      return true
    }
    if selector == #selector(NSResponder.cancelOperation(_:)) {
      dismiss()
      return true
    }
    return false
  }
}

extension SelectionView {
  var inkAppearanceValue: InkAppearance? {
    guard inkEnabled, ready, !styleInspectorOpen else { return nil }
    if ink.tool == .move, let i = ink.selected {
      let m = ink.marks[i]
      guard [.arrow, .rectangle].contains(m.kind) else { return nil }
      return .init(
        target: .object(m.id), name: m.kind == .arrow ? "这支箭头" : "这个方框", color: m.color,
        width: m.lineWidth / frozenFrame!.scale)
    }
    if ink.tool == .arrow || ink.tool == .box {
      return .init(
        target: .pen(ink.tool), name: "下一笔 · " + ink.tool.label, color: ink.color, width: ink.weight
      )
    }
    return nil
  }
  func setInkAppearance(_ target: InkTarget, _ change: InkChange) {
    guard inkAppearanceValue?.target == target else { return }
    switch target {
    case .pen:
      switch change {
      case .color(let c): ink.color = c
      case .width(let w): ink.weight = w
      }
    case .object(let id):
      guard let i = ink.selected, ink.marks[i].id == id else { return }
      if !groupingInk { ink.before = inkState }
      switch change {
      case .color(let c): ink.marks[i].color = c
      case .width(let w): ink.marks[i].lineWidth = w * frozenFrame!.scale
      }
      if !groupingInk { recordInkStep() }
    }
    needsDisplay = true
    if let current = inkAppearanceValue { inkPanel.display(current) }
    toolbar.undoInk.isEnabled = !ink.past.isEmpty
  }
  func groupInk(_ active: Bool) {
    guard case .object? = inkAppearanceValue?.target else { return }
    groupingInk = active
    if active {
      ink.before = inkState
    } else {
      recordInkStep()
      toolbar.undoInk.isEnabled = !ink.past.isEmpty
    }
  }
  func hideInkControls() {
    guard allowsMarkup else { return }
    inkPanel.isHidden = true
    inkPanel.chip.isHidden = true
  }
  func closeInkPanel(focus: Bool = false) {
    guard allowsMarkup, !inkPanel.isHidden else { return }
    inkPanel.isHidden = true
    if focus { window?.makeFirstResponder(inkPanel.chip) } else { window?.makeFirstResponder(self) }
    refresh()
  }
  @objc func toggleInkPanel() {
    guard let v = inkAppearanceValue else { return }
    if !inkPanel.isHidden {
      closeInkPanel(focus: true)
      return
    }
    inkPanel.isHidden = false
    inkPanel.display(v, forceHex: true)
    refresh()
    window?.makeFirstResponder(inkPanel.colors.first)
  }
  func layoutInkControls() {
    guard let v = inkAppearanceValue else {
      hideInkControls()
      return
    }
    let p = inkPanel
    if p.value?.target != v.target { p.isHidden = true }
    p.display(v)
    p.chip.isHidden = false
    let visibleSpace = bounds.insetBy(dx: 5, dy: 5)
    func place(
      _ size: CGSize, around r: CGRect, avoid: [CGRect], object: CGRect? = nil,
      preferSide: Bool = false
    )
      -> CGRect
    {
      let up = CGPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 9)
      let down = CGPoint(x: up.x, y: r.maxY + 9)
      let right = CGPoint(x: r.maxX + 9, y: r.midY - size.height / 2)
      let left = CGPoint(x: r.minX - size.width - 9, y: right.y)
      let besideObject =
        object.map { shape in
          [
            CGPoint(x: max(r.maxX, shape.maxX) + 9, y: r.maxY - size.height),
            CGPoint(x: min(r.minX, shape.minX) - size.width - 9, y: r.maxY - size.height),
          ]
        } ?? []
      let starts =
        (preferSide ? [right, left, up, down] : [up, down, right, left]) + besideObject + [
          .init(x: toolbar.frame.minX, y: toolbar.frame.minY - size.height - 8),
          .init(x: visibleSpace.minX, y: visibleSpace.minY),
          .init(x: visibleSpace.maxX - size.width, y: visibleSpace.minY),
        ]
      let candidates = starts.map { pt in
        CGRect(
          x: min(max(pt.x, visibleSpace.minX), visibleSpace.maxX - size.width).rounded(),
          y: min(max(pt.y, visibleSpace.minY), visibleSpace.maxY - size.height).rounded(),
          width: size.width, height: size.height)
      }
      // Earlier exclusions have priority: never park over the primary toolbar if another slot exists.
      return candidates.min { a, b in
        for exclusion in avoid {
          let r = exclusion.insetBy(dx: -3, dy: -3)
          let ca = a.intersects(r)
          let cb = b.intersects(r)
          if ca != cb { return !ca }
        }
        return false
      }!
    }
    let object = ink.selected.map {
      ink.marks[$0].bounds.pixels(in: bounds.size).insetBy(dx: -5, dy: -5).intersection(rectangle)
    }
    let anchor = object.flatMap { $0.isNull ? nil : $0 }
    p.chip.frame = place(
      CGSize(width: v.name.hasPrefix("下一笔") ? 166 : 145, height: 34),
      around: anchor ?? toolbar.frame, avoid: [toolbar.frame] + (anchor.map { [$0] } ?? []),
      preferSide: anchor == nil)
    if !p.isHidden {
      let others = ink.marks.enumerated().compactMap { i, m -> CGRect? in
        guard i != ink.selected, [.arrow, .rectangle].contains(m.kind) else { return nil }
        return m.bounds.pixels(in: bounds.size).insetBy(dx: -3, dy: -3).intersection(rectangle)
      }
      p.frame = place(
        p.frame.size, around: p.chip.frame,
        avoid: [toolbar.frame, p.chip.frame] + (anchor.map { [$0] } ?? []) + others,
        object: anchor, preferSide: true)
    }
  }
}
