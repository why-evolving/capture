import AppKit
import CaptureCore

/// Display-relative geometry survives moving the crop; only cropped pixels enter a document.
@MainActor
final class SelectionInk {
  enum Tool: Int, CaseIterable {
    case move, arrow, box, mask, pen, text, counter, line, ellipse, highlight
    var kind: AnnotationKind? { [nil,.arrow,.rectangle,.pixelate,.pen,.text,.counter,.line,.ellipse,.highlight][rawValue] }
    var label: String { self == .box ? "方框" : (kind?.label ?? "调整") }
    var symbol: String { kind?.symbol ?? "cursorarrow" }
    var shortcut: String { ["v","a","r","m","p","t","n","l","o","h"][rawValue] }
    var editsEdges: Bool { [.move, .arrow, .line, .box, .ellipse].contains(self) }
  }
  var nextNumber: String {
    String((marks.filter { $0.kind == .counter }.compactMap { Int($0.text) }.max() ?? 0) + 1)
  }
  var tool = Tool.move, mask: AnnotationKind = .pixelate
  var textKind: AnnotationKind = .text, emphasis: AnnotationKind = .highlight
  var brush = false, brushWidth = 20.0, blurRadius = 12.0, opacity = 0.45
  var blurPreview = SelectionBlurPreview()
  /// Optional native test probe. AppKit's cleared dirty flag alone does not certify a draw.
  var onDraw: (() -> Void)?
  var drawingKind: AnnotationKind? {
    switch tool {
    case .text: return textKind
    case .highlight: return emphasis
    case .mask: return mask
    default: return tool.kind
    }
  }
  var highlighter = RGBColor(hex: "FFD438")
  var color = RGBColor(hex: "CE4138"), weight = 3.0
  var marks: [Annotation] = []
  var selection = Set<Int>()
  var selected: Int? {
    get { selection.count == 1 ? selection.first : nil }
    set { selection = newValue.map { [$0] } ?? [] }
  }
  struct Hit: Equatable {
    let index: Int
    let handle: Int?
  }
  var hover: Hit?
  var mosaic: CGImage?, mosaicTask: Task<Void, Never>?
  struct Snapshot: Equatable {
    var rectangle: CGRect, marks: [Annotation], windowID: CGWindowID?, windowMode: Bool
    var selection: Set<Int> = []
    func matchesContent(_ rhs: Snapshot) -> Bool {
      rectangle == rhs.rectangle && marks == rhs.marks && windowID == rhs.windowID && windowMode == rhs.windowMode
    }
  }
  var past: [Snapshot] = [], future: [Snapshot] = [], before: Snapshot?
  var pendingReselect: Snapshot?
  enum Stroke {
    case draw(CGPoint, Annotation)
    case object(Drag)
  }
  struct Drag {
    let origin: CGPoint
    let hit: Hit
    let extend: Bool
    let duplicate: Bool
    let members: [Int]
    let extent: CGRect
  }
  var draggedFromStart = false
  var stroke: Stroke?
  deinit { mosaicTask?.cancel() }
}

extension SelectionView {
  var inkEnabled: Bool { allowsMarkup && frozenFrame != nil && !recordingSelection }
  private var imageScale: CGFloat { frozenFrame!.scale }
  private func unit(_ p: CGPoint) -> CaptureCore.UnitPoint {
    .init(p.x / bounds.width, p.y / bounds.height)
  }
  private func point(_ p: CaptureCore.UnitPoint) -> CGPoint {
    .init(x: p.x * bounds.width, y: p.y * bounds.height)
  }
  /// Only handles visible *before* the press reserve space over crop handles.
  /// A paint or privacy tool must never drag an existing mask out of the way.
  func inkHit(_ p: CGPoint, cropHandle: Bool) -> SelectionInk.Hit? {
    guard inkEnabled, ready, task == .image, draft == nil, ink.tool.editsEdges else { return nil }
    let crop = rectangle.insetBy(dx:-0.01, dy:-0.01)
    func handle(_ i: Int) -> Int? {
      let points = ink.marks[i].handles.map(point)
      func distance(_ index: Int) -> CGFloat { hypot(points[index].x-p.x, points[index].y-p.y) }
      guard let h = points.indices.min(by: { distance($0) < distance($1) }),
            crop.contains(points[h]), distance(h) <= 7 else { return nil }
      return h
    }
    if let i = ink.selected, let h = handle(i) { return .init(index: i, handle: h) }
    if cropHandle || !crop.contains(p) { return nil }
    for kind in Annotation.selectionOrder.reversed() {
      for i in ink.marks.indices.reversed() where ink.marks[i].kind == kind {
        let direct = [.arrow, .line, .rectangle, .ellipse].contains(kind)
        let h = direct ? handle(i) : nil
        guard h != nil || ink.marks[i].hits(p, size:bounds.size, pixelsToPoints:1/imageScale) else { continue }
        guard direct || ink.tool == .move else { return nil }
        return .init(index: i, handle: ink.selection.count > 1 && ink.selection.contains(i) ? nil : h)
      }
    }
    return nil
  }
  func beginInk(_ p: CGPoint, hit: SelectionInk.Hit?, flags: NSEvent.ModifierFlags) -> Bool {
    let inside = rectangle.insetBy(dx: -0.01, dy: -0.01).contains(p)
    guard inkEnabled, ready, inside || hit != nil else { return false }
    ink.draggedFromStart = false
    ink.hover = nil
    if let hit {
      let extend = flags.contains(.shift)
      if extend { ink.selection.insert(hit.index) }
      else if !ink.selection.contains(hit.index) { ink.selected = hit.index }
      ink.stroke = .object(.init(origin: p, hit: hit, extend: extend, duplicate: flags.contains(.option),
                                 members: ink.selection.sorted(), extent: selectedExtent))
    } else if ink.tool != .move {
      ink.selected = nil
      let kind = ink.drawingKind!
      var mark = Annotation(kind:kind,start:unit(p),end:unit(p),color:ink.color,lineWidth:ink.weight*imageScale)
      if kind == .highlight { mark.color = ink.highlighter }
      if kind.isMask && ink.brush { mark.points = [mark.start]; mark.lineWidth = ink.brushWidth * imageScale }
      if kind == .blur { mark.blurRadius = ink.blurRadius }
      if kind == .pen { mark.points = [mark.start] }
      if kind == .counter { mark.text = ink.nextNumber }
      ink.stroke = .draw(p,mark)
    } else { return false }
    toolbar.isHidden = true
    needsDisplay = true
    return true
  }
  func dragInk(_ p: CGPoint, shift: Bool) {
    guard let stroke = ink.stroke else { return }
    let clamp: (CGPoint) -> CGPoint = { q in
      CGPoint(
        x: max(self.rectangle.minX, min(self.rectangle.maxX, q.x)),
        y: max(self.rectangle.minY, min(self.rectangle.maxY, q.y)))
    }
    var end = clamp(p)
    switch stroke {
    case .draw(let a, var m):
      if hypot(p.x-a.x,p.y-a.y) >= 3 { ink.draggedFromStart = true }
      if shift && [.rectangle,.ellipse].contains(m.kind) {
        let dx = end.x - a.x
        let dy = end.y - a.y
        let d = min(abs(dx), abs(dy))
        end = CGPoint(x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d))
      } else if shift && [.arrow,.line].contains(m.kind) {
        let angle = (atan2(end.y - a.y, end.x - a.x) / (.pi / 4)).rounded() * (.pi / 4)
        let vx = cos(angle)
        let vy = sin(angle)
        let len = min(
          hypot(end.x - a.x, end.y - a.y),
          abs(vx) < 1e-8 ? .infinity : (vx > 0 ? rectangle.maxX - a.x : rectangle.minX - a.x) / vx,
          abs(vy) < 1e-8 ? .infinity : (vy > 0 ? rectangle.maxY - a.y : rectangle.minY - a.y) / vy)
        end = CGPoint(x: a.x + vx * len, y: a.y + vy * len)
      }
      m.end = unit(end).clamped
      if m.kind == .pen || m.isBrush, m.points?.last != m.end {
        if m.points!.count < 4096 { m.points?.append(m.end) }
        else { outputError = "单笔过长，请松手后继续绘制" }
      }
      if m.kind == .counter { m.start = m.end }
      ink.stroke = .draw(a, m)
    case .object(let drag):
      guard let before = ink.before else { return }
      let delta = CGPoint(x:p.x-drag.origin.x, y:p.y-drag.origin.y)
      if !ink.draggedFromStart {
        guard hypot(delta.x, delta.y) >= 3 else { return }
        if drag.duplicate, !copyInk(drag.members) { ink.stroke = nil; ink.before = nil; refresh(); return }
        ink.draggedFromStart = true
      }
      if let h = drag.hit.handle, !drag.duplicate, drag.members.count == 1 {
        ink.marks[drag.hit.index].resize(handle: h, to: unit(end).clamped)
      } else {
        NSCursor.closedHand.set()
        translateInk(from: before.marks, members: drag.members, extent: drag.extent, by: delta)
      }
    }
    needsDisplay = true
  }
  func endInk() {
    if case .draw(let a, let m) = ink.stroke {
      let b = point(m.end)
      if m.kind.isText {
        beginText(at:a)
      } else if m.kind == .counter || m.isBrush || (ink.draggedFromStart && (m.kind == .pen ||
        ([.arrow,.line].contains(m.kind) ? hypot(a.x-b.x,a.y-b.y) >= 3 : min(abs(a.x-b.x),abs(a.y-b.y)) >= 1))) {
        if ink.marks.count < 500 { ink.marks.append(m) } else { NSSound.beep() }
      }
    } else if case .object(let drag) = ink.stroke, !ink.draggedFromStart {
      if !drag.extend { ink.selected = drag.hit.index }
      else if ink.before?.selection.contains(drag.hit.index) == true { ink.selection.remove(drag.hit.index) }
    } else if case .object(let drag) = ink.stroke, drag.hit.handle != nil,
              drag.members.count == 1, !drag.duplicate, let before = ink.before {
      let i = drag.hit.index, mark = ink.marks[i]
      let size = mark.bounds.pixels(in: bounds.size).size
      let isLine = [.line, .arrow].contains(mark.kind)
      // Crossing the opposite endpoint is valid; collapsing onto it would
      // silently make a mask disappear or leave an ungrabbable arrow.
      if isLine ? hypot(size.width, size.height) < 3 : min(size.width, size.height) < 1 {
        ink.marks[i] = before.marks[i]
      }
    }
    ink.stroke = nil
  }
  func prepareMosaic() {
    guard ink.mosaic == nil, ink.mosaicTask == nil, let frame = frozenFrame else { return }
    ink.mosaicTask = Task { [weak self] in
      do {
        let image = try await Task.detached(priority: .userInitiated) {
          try SelectionGrid().miniature(frame.image)
        }.value
        guard let self, !Task.isCancelled else { return }
        self.ink.mosaic = image
        self.needsDisplay = true
      } catch {
        guard let self, !Task.isCancelled else { return }
        self.ink.mask = .redact
        self.toolbar.hint.stringValue = "像素化不可用，请用实心遮挡"
        NSSound.beep()
      }
    }
  }
  func drawInk(in crop: CGRect) {
    guard inkEnabled else { return }
    defer { ink.onDraw?() }
    var list = ink.marks
    if case .draw(_, let m) = ink.stroke { list.append(m) }
    for kind in Annotation.selectionOrder {
      for m in list where m.kind == kind {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSBezierPath(rect: crop).addClip()
        if kind.isMask, let frame = frozenFrame, let context = NSGraphicsContext.current?.cgContext {
          context.scaleBy(x:1/imageScale, y:1/imageScale)
          context.addPath(m.maskPath(in: CGSize(width: frame.image.width, height: frame.image.height)))
          context.clip()
          context.scaleBy(x:imageScale, y:imageScale)
          if kind == .blur, ink.blurPreview.draw(frame: frame, crop: crop, radius: m.effectiveBlur, in: self) {
            continue
          }
          if kind == .pixelate, let image = ink.mosaic {
            let size = CGSize(
              width: CGFloat(image.width * SelectionGrid.step) / imageScale,
              height: CGFloat(image.height * SelectionGrid.step) / imageScale)
            NSGraphicsContext.current?.imageInterpolation = .none
            NSImage(cgImage: image, size: size).draw(
              in: CGRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1,
              respectFlipped: true, hints: nil)
            let grid = CGFloat(SelectionGrid.step)
            let native = SelectionGeometry.pixelRectangle(for: crop, backingScale: imageScale)
            let inner = CGRect(
              x: ceil(native.minX / grid) * grid, y: ceil(native.minY / grid) * grid,
              width: max(0, floor(native.maxX / grid) * grid - ceil(native.minX / grid) * grid),
              height: max(0, floor(native.maxY / grid) * grid - ceil(native.minY / grid) * grid))
            let border = NSBezierPath(
              rect: native.applying(.init(scaleX: 1 / imageScale, y: 1 / imageScale)))
            border.append(
              NSBezierPath(rect: inner.applying(.init(scaleX: 1 / imageScale, y: 1 / imageScale))))
            border.windingRule = .evenOdd
            NSColor(white: 15 / 255, alpha: 1).setFill()
            border.fill()
          } else {
            // The opaque fallback is only for missing effects. Drawing it
            // under a ready filter leaves a dark outline at antialiased edges.
            NSColor(white: 0.06, alpha: 1).setFill()
            crop.fill()
          }
        } else {
          guard let context = NSGraphicsContext.current?.cgContext, let source = frozenFrame?.image else { continue }
          context.translateBy(x:0,y:bounds.height)
          context.scaleBy(x:1/imageScale,y:-1/imageScale)
          context.textMatrix = .identity
          EditedImageRenderer.draw(m,in:context,size:CGSize(width:source.width,height:source.height),source:source)
        }
      }
    }
    guard ready, cancelRecognition == nil else { return }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSBezierPath(rect: crop.insetBy(dx:-5,dy:-5)).addClip()
    if let hover = ink.hover, !ink.selection.contains(hover.index) {
      drawInkFocus(ink.marks[hover.index], selected: false)
    }
    for i in ink.selection { drawInkFocus(ink.marks[i], selected: true) }
  }

  /// Painted on the overlay only, never part of a delivered Annotation.
  private func drawInkFocus(_ mark: Annotation, selected: Bool) {
    let stroke = mark.lineWidth / imageScale
    let accent = CaptureTheme.accentNS
    let halo: NSBezierPath
    if [.line,.arrow].contains(mark.kind) {
      halo = NSBezierPath()
      halo.move(to: point(mark.start))
      halo.line(to: point(mark.end))
      halo.lineCapStyle = .round
      halo.lineWidth = stroke + 7
      accent.withAlphaComponent(selected ? 0.19 : 0.12).setStroke()
    } else {
      let pad = mark.isBrush || [.rectangle,.ellipse].contains(mark.kind) ? stroke / 2 + 3 : 3
      let r = mark.bounds.pixels(in: bounds.size).insetBy(dx: -pad, dy: -pad)
      halo = mark.kind == .ellipse ? NSBezierPath(ovalIn: r) : NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
      halo.lineWidth = 1.5
      if !selected { halo.setLineDash([4,3], count: 2, phase: 0) }
      accent.withAlphaComponent(selected ? 0.9 : 0.7).setStroke()
    }
    halo.stroke()
    guard !selected || ink.selection.count == 1 else { return }
    for p in mark.handles.map(point) {
      let r = CGRect(x: p.x-4, y: p.y-4, width: 8, height: 8)
      let dot = NSBezierPath(ovalIn: r)
      (selected ? accent : NSColor.white).setFill()
      dot.fill()
      (selected ? NSColor.white : accent).setStroke()
      dot.lineWidth = 1.5
      dot.stroke()
    }
  }
}

extension SelectionView {
  @objc func inkTool(_ sender: NSButton) {
    guard finishText() else { return }
    let next = SelectionInk.Tool(rawValue: sender.tag)!
    if next == ink.tool && next != .move && ink.selection.isEmpty {
      if next == .mask { inkMenu(sender) } else { toggleInkPanel() }
      return
    }
    selectTool(next)
  }
  func selectTool(_ next:SelectionInk.Tool) {
    outputError=nil
    closeInkPanel()
    if styleInspectorOpen { toolbar.inspector.onClose?() }
    ink.selected = nil
    ink.tool = next
    if next == .mask && ink.mask == .pixelate { prepareMosaic() }
    refresh()
    window?.makeFirstResponder(self)
  }
  func updateInkControls() {
    for (i, b) in toolbar.inkButtons.enumerated() {
      b.state = i == ink.tool.rawValue ? .on : .off
      b.setAccessibilityValue(b.state == .on ? "已选中" : "未选中")
    }
    let b = toolbar.inkButtons[3]
    b.image = NSImage(systemSymbolName: ink.mask.symbol, accessibilityDescription: nil)
    b.toolTip = "遮挡 · M 像素化 / B 实心 · 可改为涂抹或模糊"
    b.setAccessibilityLabel(b.toolTip!)
    let arrow = toolbar.inkButtons[SelectionInk.Tool.arrow.rawValue]
    arrow.toolTip = "箭头  A · 拖箭身移动，拖端点转向，空白处继续画"
    toolbar.inkButtons[SelectionInk.Tool.text.rawValue].toolTip = "文字  T · 定位标签、文字水印"
    toolbar.inkButtons[SelectionInk.Tool.highlight.rawValue].toolTip = "高亮  H · 荧光笔、聚光"
    // History commands are momentary; a click must not leave a tool-selection tint.
    toolbar.undoInk.state = .off
    toolbar.redoInk.state = .off
    toolbar.redoInk.isEnabled = !ink.future.isEmpty
    toolbar.undoInk.isEnabled = !ink.past.isEmpty
    toolbar.needsLayout = true
  }
  @objc func inkMenu(_ sender: NSButton) {
    guard finishText() else { return }
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    func item(_ title: String, _ tag: Int, checked: Bool = false, enabled: Bool = true) {
      let i = NSMenuItem(title: title, action: #selector(inkCommand(_:)), keyEquivalent: "")
      i.tag = tag
      i.target = self
      i.state = checked ? .on : .off
      i.isEnabled = enabled
      menu.addItem(i)
    }
    if sender === toolbar.inkMore {
      if !ink.selection.isEmpty {
        if canReverseArrow { item("反向箭头", 23) }
        item("创建副本　⌘D", 24)
        item("删除已选标记　⌫", 25)
        menu.addItem(.separator())
      }
      if toolbar.pin.isHidden { item("置顶选区　⌘P",32) }
      if toolbar.scroll.isHidden { item("转为长截图",33) }
      if toolbar.styles.isHidden {
        let styles = NSMenuItem(title:"本次样式",action:nil,keyEquivalent:"")
        styles.submenu = toolbar.styles.menu?.copy() as? NSMenu
        menu.addItem(styles)
      }
      item("查找敏感信息…",34)
      appendFlowCommands(to: menu)
      item("提取文字并复制　⇧⌘C",30)
      item("另存为 PNG…　⌘S",31)
      let overflow = SelectionInk.Tool.allCases.filter { toolbar.inkButtons[$0.rawValue].isHidden }
      if !overflow.isEmpty {
        menu.addItem(.separator())
        for tool in overflow {
          item(tool.label+"　"+tool.shortcut.uppercased(),100+tool.rawValue,checked:ink.tool == tool)
        }
      }
      menu.addItem(.separator())
      item("重做　⇧⌘Z", 20, enabled: !ink.future.isEmpty)
      item("重新框选", 21)
      item("取消截图　Esc", 22)
    } else if ink.tool == .mask {
      item("像素马赛克", 10, checked: ink.mask == .pixelate)
      item("实心遮挡", 11, checked: ink.mask == .redact)
      item("模糊", 12, checked: ink.mask == .blur)
    }
    menu.popUp(
      positioning: nil, at: CGPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 3 : -3),
      in: sender)
  }
  @objc func inkCommand(_ sender: NSMenuItem) {
    if let tool = SelectionInk.Tool(rawValue:sender.tag-100) { selectTool(tool); return }
    switch sender.tag {
    case 10, 11, 12:
      setMask([.pixelate,.redact,.blur][sender.tag - 10]); return
    case 34: inspectPrivacy(); return
    case 30: performIntent(.recognize);return
    case 31: performIntent(.save);return
    case 32: pinCrop(); return
    case 33: stageScroll(); return
    case 20: travelInk(redo: true)
    case 21: redrawSelection()
    case 22: cancelSelection()
    case 23: reverseArrow(); return
    case 24: duplicateInk(); return
    case 25: deleteInk(); return
    default: preconditionFailure()
    }
    refresh()
    window?.makeFirstResponder(self)
  }
}
