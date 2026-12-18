import AppKit
import CaptureCore

enum InkTarget: Equatable {
  case object(UUID)
  case pen(SelectionInk.Tool)
}
struct InkAppearance: Equatable {
  let target: InkTarget, name: String, color: CaptureCore.RGBColor, width: Double
  var minimumFont = 0.0
  var colorOnly = false
  var widthLabel: String { (minimumFont>0 ? max(minimumFont,width*5) : width).formatted(.number.precision(.fractionLength(0...1))) + " pt" }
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
  private static let highlightPalette = [
    ("明黄", "FFD438"), ("薄荷", "16D69E"), ("天蓝", "219DFF"), ("粉红", "FF649F"), ("紫罗兰", "9061FF")
  ]
  private var activePalette: [(String,String)] { value?.colorOnly == true ? Self.highlightPalette : Self.palette }
  private let sizeCaption = CaptureAlignedLabel(caption: "大小")
  static let weights = [2.0, 3, 5]
  let chip = CapturePanelButton(caption: "", target: nil, action: nil)
  let titleLabel = CaptureAlignedLabel(caption: ""), widthLabel = CaptureAlignedLabel(caption: "")
  let hex = CapturePanelField(input: "")
  let slider = InkWidthSlider(
    settingValue: 3, minValue: 1, maxValue: 12, target: nil, action: nil)
  let apply = CapturePanelButton(caption: "应用", target: nil, action: nil)
  let close = CapturePanelButton(
    symbol: NSImage(systemSymbolName: "xmark", accessibilityDescription: "收起属性")!, target: nil,
    action: nil)
  private let errorLabel = CaptureAlignedLabel(caption: "请输入六位 HEX，例如 #365BDD")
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
      let l = CaptureAlignedLabel(caption: s)
      l.font = .systemFont(ofSize: 12)
      l.textColor = .secondaryLabelColor
      put(l, 12, y, 54, 30)
    }
    titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    put(titleLabel, 12, 6, 188, 30)
    close.target = self
    close.action = #selector(dismiss)
    close.quiet = true
    put(close, 206, 6, 30, 30)
    caption("颜色", 40)
    caption("自定义", 76)
    sizeCaption.font = .systemFont(ofSize: 12)
    sizeCaption.textColor = .secondaryLabelColor
    put(sizeCaption,12,122,62,18)
    for (i, p) in Self.palette.enumerated() {
      let b = CapturePanelButton(caption: "", target: self, action: #selector(pick(_:)))
      b.tag = i
      b.imagePosition = .imageOnly
      b.setAccessibilityLabel(p.0)
      b.toolTip = p.0
      b.quiet = true
      put(b, CGFloat(70 + i * 34), 40, 30, 30)
      colors.append(b)
    }
    hex.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    hex.setAccessibilityLabel("自定义标注颜色 HEX")
    hex.delegate = self
    put(hex, 70, 76, 110, 30)
    apply.target = self
    apply.action = #selector(commitHex)
    put(apply, 188, 76, 48, 30)
    errorLabel.font = .systemFont(ofSize: 10)
    errorLabel.textColor = .systemRed
    put(errorLabel, 70, 108, 166, 14)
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
      put(b, CGFloat(12 + i * 34), 144, 30, 30)
      widths.append(b)
    }
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(slide)
    slider.setAccessibilityLabel("线宽（点）")
    slider.altIncrementValue = 0.5
    put(slider, 120, 144, 116, 30)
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
      sizeCaption.isHidden = new.colorOnly
      widthLabel.isHidden = new.colorOnly
      slider.isHidden = new.colorOnly
      widths.forEach { $0.isHidden = new.colorOnly }
      setFrameSize(CGSize(width: 248,height: new.colorOnly ? 126 : 183))
      chip.title = new.name + (new.colorOnly ? "" : " · " + new.widthLabel) + "  ⌄"
      chip.image = Self.sample(width: new.width, color: c, circle: false)
      chip.imagePosition = .imageLeading
      chip.imageHugsTitle = true
      chip.setAccessibilityLabel("\(new.name)，#\(new.color.hex)，" + (new.colorOnly ? "调整颜色" : "\(new.widthLabel)，调整外观"))
      chip.toolTip = "调整" + new.name + (new.colorOnly ? "的颜色" : "的颜色与线宽")
      titleLabel.stringValue = new.name + "的外观"
      widthLabel.stringValue = new.widthLabel
      slider.doubleValue = new.width
      if forceHex || old?.color != new.color || old?.target != new.target {
        hex.stringValue = "#" + new.color.hex
        errorLabel.isHidden = true
      }
      for (i, b) in colors.enumerated() {
        b.toolTip = activePalette[i].0
        b.setAccessibilityLabel(activePalette[i].0)
        let p = CaptureCore.RGBColor(hex: activePalette[i].1)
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
      let c = CaptureCore.RGBColor(hex: activePalette[b.tag].1)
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
    guard ink.selection.count <= 1 else { return nil }
    if let i = ink.selected {
      let m = ink.marks[i]
      guard !m.kind.isMask, m.kind != .spotlight else { return nil }
      return .init(
        target: .object(m.id), name: "已选" + (m.kind == .rectangle ? "方框" : m.kind.label), color: m.color,
        width: m.lineWidth / frozenFrame!.scale, minimumFont:m.kind.isText ? 16/frozenFrame!.scale : 0, colorOnly:m.kind == .highlight)
    }
    if ink.tool == .highlight {
      guard ink.emphasis == .highlight else { return nil }
      return .init(target:.pen(.highlight), name:"下一笔 · 高亮", color: ink.highlighter, width: 5, colorOnly:true)
    }
    if ink.tool != .mask && ink.tool != .move {
      return .init(
        target: .pen(ink.tool), name: "下一笔 · " + (ink.tool == .text ? ink.textKind.label : ink.tool.label) + (ink.tool == .counter ? " " + ink.nextNumber : ""), color: ink.color, width: ink.weight, minimumFont:ink.tool == .text ? 16/frozenFrame!.scale : 0
      )
    }
    return nil
  }
  func setInkAppearance(_ target: InkTarget, _ change: InkChange) {
    guard inkAppearanceValue?.target == target else { return }
    switch target {
    case .pen(.highlight):
      if case .color(let color) = change { ink.highlighter = color }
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
      case .width(let w):
        let m = ink.marks[i]
        let scale = frozenFrame!.scale
        if m.kind.isText {
          let ratio=max(16,w*scale*5)/max(16,m.lineWidth*5)
          let size=m.bounds.pixels(in:bounds.size).size
          let width=ceil(size.width*ratio),height=ceil(size.height*ratio)
          guard width<=rectangle.width,height<=rectangle.height else {
            outputError="字号过大，请扩大选区";inkPanel.slider.doubleValue=m.lineWidth/scale;needsDisplay=true;return
          }
          let x=min(m.start.x*bounds.width,rectangle.maxX-width)
          let y=min(m.start.y*bounds.height,rectangle.maxY-height)
          ink.marks[i].start = .init(x/bounds.width,y/bounds.height)
          ink.marks[i].end = .init((x+width)/bounds.width,(y+height)/bounds.height)
        }
        ink.marks[i].lineWidth = w * scale
      }
      if !groupingInk { recordInkStep() }
    }
    needsDisplay = true
    if let current = inkAppearanceValue { inkPanel.display(current);quickBar.sync() }
    toolbar.redoInk.isEnabled = !ink.future.isEmpty
    toolbar.undoInk.isEnabled = !ink.past.isEmpty
  }
  func setMask(_ kind:AnnotationKind) {
    guard kind.isMask else { return }
    if let i=ink.selected, ink.marks[i].kind.isMask {
      ink.before=inkState
      ink.marks[i].kind = kind
      ink.marks[i].blurRadius = kind == .blur ? ink.marks[i].blurRadius ?? ink.blurRadius : nil
      recordInkStep()
    } else { ink.mask=kind }
    if kind == .pixelate { prepareMosaic() }
    refresh();window?.makeFirstResponder(self)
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
    quickBar.isHidden = true
  }
  func closeInkPanel(focus: Bool = false) {
    guard allowsMarkup, !inkPanel.isHidden else { return }
    inkPanel.isHidden = true
    refresh()
    if focus { window?.makeFirstResponder(inkPanel.chip) } else { window?.makeFirstResponder(self) }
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
    let group = ink.selection.count > 1
    let objectKind = ink.selected.map { ink.marks[$0].kind }
    let kind = group ? nil : (objectKind ?? ink.drawingKind)
    let masking = kind?.isMask == true
    let modeOnly = masking || kind == .spotlight
    let showMode = modeOnly || kind == .highlight || kind == .callout || kind == .watermark || (kind == .text && objectKind == nil)
    guard ready, inkEnabled, draft == nil, !styleInspectorOpen, group || modeOnly || inkAppearanceValue != nil else {
      hideInkControls(); return
    }
    let p = inkPanel
    let t = toolbar.frame
    let visibleSpace = bounds.insetBy(dx: 6, dy: 6)
    toolbar.layoutSubtreeIfNeeded()
    let toolButton = toolbar.inkButtons[ink.tool.rawValue]
    let toolCenter = t.minX + (toolButton.isHidden ? toolbar.inkMore : toolButton).frame.midX
    let object = selectedExtent.insetBy(dx: -5, dy: -5).intersection(rectangle)
    let anchor = object.isNull ? nil : object

    // Keep one tier of controls at a time. Prefer the side of the toolbar outside
    // the selection, then shift horizontally to clear the object being edited.
    func position(_ size: CGSize, avoiding others: [CGRect] = []) -> CGRect {
      let down = t.maxY + 6, up = t.minY - size.height - 6
      let rows = t.minY >= rectangle.maxY ? [down, up] : [up, down]
      var columns = [toolCenter - size.width/2, t.maxX - size.width, t.minX]
      if let anchor { columns += [anchor.maxX + 8, anchor.minX - size.width - 8] }
      if !others.isEmpty { columns += [visibleSpace.maxX - size.width, visibleSpace.minX] }
      let candidates = rows.flatMap { y in
        columns.map { x in
          CGRect(x: min(max(x, visibleSpace.minX), visibleSpace.maxX - size.width).rounded(),
                 y: min(max(y, visibleSpace.minY), visibleSpace.maxY - size.height).rounded(),
                 width: size.width, height: size.height)
        }
      }
      let handles = ink.tool == .move ? SelectionHandle.allCases.map { handle in
        CGRect(origin:handle.point(in:rectangle),size:.zero).insetBy(dx:-6, dy:-6)
      } : []
      let exclusions = [t] + (anchor.map { [$0] } ?? []) + handles + others
      return candidates.min { a, b in
        for exclusion in exclusions {
          let r = exclusion.insetBy(dx: -3, dy: -3)
          if a.intersects(r) != b.intersects(r) { return !a.intersects(r) }
        }
        return false
      }!
    }

    let bar = quickBar
    if group || modeOnly || p.value?.target != inkAppearanceValue?.target { p.isHidden = true }
    if let v = inkAppearanceValue { p.display(v) }
    bar.isHidden = !p.isHidden
    p.chip.isHidden = group || modeOnly || !p.isHidden
    if p.isHidden {
      let paletteWidth: CGFloat = p.value?.colorOnly == true ? 356 : 456
      let flipLabel = objectKind == .callout
      let trailing: CGFloat = canReverseArrow || flipLabel ? 62 : 0
      let preferred: CGFloat = group ? 244 : (masking ? 376 : (kind == .spotlight ? 226 : paletteWidth + trailing))
      let maskRow = masking && (objectKind == nil || kind == .blur || ink.selected.map { ink.marks[$0].isBrush } == true)
      let height: CGFloat = (maskRow || (showMode && !modeOnly && !flipLabel)) ? 78 : 42
      bar.frame = position(CGSize(width:min(t.width, preferred), height:height))
      bar.arrange(noPalette:modeOnly, reverse:canReverseArrow, trailing:trailing, selectedCount:ink.selection.count)
      bar.modes.isHidden = !showMode
      if showMode, let kind {
        let top: CGFloat = modeOnly || flipLabel ? 0 : 36
        let x = flipLabel ? bar.bounds.width - trailing : 0
        bar.modes.frame = CGRect(x:x,y:top,width:bar.bounds.width-x,height:height-top)
        bar.modes.show(kind, in:self)
      }
      if !group && !modeOnly { bar.sync() }
    } else {
      let others = ink.marks.enumerated().compactMap { i, m -> CGRect? in
        guard i != ink.selected else { return nil }
        return m.bounds.pixels(in: bounds.size).insetBy(dx: -3, dy: -3).intersection(rectangle)
      }
      p.frame = position(p.frame.size, avoiding: others)
    }
  }
}

final class InkQuickBar: NSView {
  private let panel: InkAppearancePanel
  private(set) var shortcuts=[CapturePanelButton]()
  let modes = InkModeStrip(frame:.zero)
  override var isFlipped: Bool { true }
  private let groupLabel = CaptureAlignedLabel(caption: "")
  let reverse = CapturePanelButton(caption:"反向",target:nil,action:nil)
  let duplicate = CapturePanelButton(caption:"创建副本",target:nil,action:nil)
  let delete = CapturePanelButton(caption:"删除",target:nil,action:nil)
  var onMask: ((AnnotationKind)->Void)?
  init(panel: InkAppearancePanel) {
    self.panel=panel
    super.init(frame:.zero)
    isHidden=true
    wantsLayer=true
    layer?.cornerRadius=13
    updateColors()
    layer?.borderWidth=1
    groupLabel.font = .monospacedDigitSystemFont(ofSize:12, weight:.medium)
    addSubview(groupLabel)
    for (button, tip) in [(reverse, "对调箭头起点和终点"), (duplicate, "创建副本（⌘D）"), (delete, "删除已选标记（⌫）")] {
      button.quiet = true
      button.toolTip = tip
      button.setAccessibilityLabel(tip)
      addSubview(button)
    }
    for (i,source) in (panel.colors+panel.widths).enumerated() {
      let b=CapturePanelButton(caption:"",target:self,action:#selector(apply(_:)))
      b.quiet=true;b.tag=i;b.imagePosition = .imageOnly
      b.toolTip=source.toolTip;b.setAccessibilityLabel(source.toolTip ?? "")
      shortcuts.append(b);addSubview(b)
    }
    addSubview(modes)
  }
  required init?(coder:NSCoder) { fatalError() }
  override func mouseDown(with event:NSEvent) {}
  override func resetCursorRects() { addCursorRect(bounds,cursor:.arrow) }
  func sync() {
    for (button,source) in zip(shortcuts,panel.colors+panel.widths) {
      button.image=source.image;button.state=source.state
      button.toolTip = source.toolTip; button.setAccessibilityLabel(source.toolTip ?? "")
      button.setAccessibilityValue(source.state == .on ? "已选中" : "未选中")
    }
  }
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
  func arrange(noPalette: Bool, reverse canReverse: Bool, trailing: CGFloat, selectedCount: Int) {
    let group = selectedCount > 1
    groupLabel.isHidden = !group
    duplicate.isHidden = !group
    delete.isHidden = !group
    reverse.isHidden = !canReverse
    if group {
      groupLabel.stringValue = "已选 \(selectedCount) 项"
      groupLabel.frame = CGRect(x:12, y:6, width:82, height:30)
      duplicate.frame = CGRect(x:96, y:6, width:80, height:30)
      delete.frame = CGRect(x:182, y:6, width:56, height:30)
    }
    if canReverse { reverse.frame = CGRect(x:bounds.width-62, y:6, width:56, height:30) }
    // Collapse complete groups, never a partial palette. The chip always opens
    // the full editor, including any widths omitted on narrower screens.
    let available = bounds.width - trailing
    let widths = available >= 436 && panel.value?.colorOnly == false
    let count = group || noPalette || available < 332 ? 0 : (widths ? shortcuts.count : panel.colors.count)
    let first = available - 4 - CGFloat(32 * count) - (widths ? 8 : 0)
    for b in shortcuts {
      b.isHidden = b.tag >= count
      let gap: CGFloat = b.tag >= panel.colors.count ? 8 : 0
      b.frame = CGRect(x: first + CGFloat(32 * b.tag) + gap, y: 6, width: 30, height: 30)
    }
    panel.chip.frame = CGRect(x: frame.minX+6, y: frame.minY+6,
                              width: count > 0 ? first-12 : available-12, height: 30)
  }
  @objc private func apply(_ b:NSButton) {
    let source=(panel.colors+panel.widths)[b.tag]
    source.sendAction(source.action,to:source.target)
    window?.makeFirstResponder(superview)
  }
}
