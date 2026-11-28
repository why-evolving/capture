import AppKit
import CaptureCore

/// Display-relative geometry survives moving the crop; only cropped pixels enter a document.
@MainActor
final class SelectionInk {
  enum Tool: Int, CaseIterable {
    case move, arrow, box, mask
    var label: String { ["调整", "箭头", "方框", "马赛克"][rawValue] }
    var symbol: String {
      ["cursorarrow", "arrow.up.right", "rectangle", "square.grid.3x3.fill"][rawValue]
    }
  }
  var tool = Tool.move, mask: AnnotationKind = .pixelate
  var color = RGBColor(hex: "CE4138"), weight = 3.0
  var marks: [Annotation] = []
  var selected: Int?
  var mosaic: CGImage?, mosaicTask: Task<Void, Never>?
  struct Snapshot: Equatable {
    var rectangle: CGRect, marks: [Annotation], windowID: CGWindowID?, windowMode: Bool
  }
  var past: [Snapshot] = [], future: [Snapshot] = [], before: Snapshot?
  var pendingReselect: Snapshot?
  enum Stroke {
    case draw(CGPoint, Annotation)
    case object(CGPoint, Int, Annotation, Int?)
  }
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
  private func corners(_ m: Annotation) -> [CGPoint] {
    let a = point(m.start)
    let b = point(m.end)
    return m.kind == .arrow ? [a, b] : [a, .init(x: b.x, y: a.y), b, .init(x: a.x, y: b.y)]
  }
  func hitMark(_ p: CGPoint) -> Int? {
    for i in ink.marks.indices.reversed() {
      let m = ink.marks[i]
      let a = point(m.start)
      let b = point(m.end)
      let r = m.bounds.pixels(in: bounds.size)
      if m.kind == .arrow {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / max(1, dx * dx + dy * dy)))
        if hypot(a.x + t * dx - p.x, a.y + t * dy - p.y) < 7 { return i }
      } else if r.insetBy(dx: -4, dy: -4).contains(p)
        && (m.kind != .rectangle || !r.insetBy(dx: 4, dy: 4).contains(p))
      {
        return i
      }
    }
    return nil
  }
  func beginInk(_ p: CGPoint, cropHandle: Bool) -> Bool {
    let inside = rectangle.insetBy(dx: -0.01, dy: -0.01).contains(p)
    guard inkEnabled, ready, inside else { return false }
    if ink.tool != .move {
      guard ink.marks.count < 500 else {
        NSSound.beep()
        return true
      }
      let k: AnnotationKind =
        ink.tool == .mask ? ink.mask : (ink.tool == .box ? .rectangle : .arrow)
      ink.stroke = .draw(
        p,
        Annotation(
          kind: k, start: unit(p), end: unit(p), color: ink.color,
          lineWidth: ink.weight * imageScale))
    } else if let i = ink.selected {
      let m = ink.marks[i]
      let h = corners(m).firstIndex { hypot($0.x - p.x, $0.y - p.y) < 7 }
      guard h != nil || (!cropHandle && hitMark(p) == i) else { return false }
      ink.stroke = .object(p, i, m, h)
    } else {
      return false
    }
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
      if shift && m.kind == .rectangle {
        let dx = end.x - a.x
        let dy = end.y - a.y
        let d = min(abs(dx), abs(dy))
        end = CGPoint(x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d))
      } else if shift && m.kind == .arrow {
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
      ink.stroke = .draw(a, m)
    case .object(let a, let i, var m, let handle):
      if let h = handle {
        let q = unit(end)
        if m.kind == .arrow {
          if h == 0 { m.start = q } else { m.end = q }
        } else {
          if h == 0 || h == 3 { m.start.x = q.x } else { m.end.x = q.x }
          if h < 2 { m.start.y = q.y } else { m.end.y = q.y }
        }
      } else {
        m.move(dx: (p.x - a.x) / bounds.width, dy: (p.y - a.y) / bounds.height)
      }
      ink.marks[i] = m
    }
    needsDisplay = true
  }
  func endInk() {
    if case .draw(let a, let m) = ink.stroke {
      let b = point(m.end)
      if m.kind == .arrow
        ? hypot(a.x - b.x, a.y - b.y) >= 3 : min(abs(a.x - b.x), abs(a.y - b.y)) >= 1
      {
        ink.marks.append(m)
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
    var list = ink.marks
    if case .draw(_, let m) = ink.stroke { list.append(m) }
    for kind in [AnnotationKind.pixelate, .redact, .arrow, .rectangle] {
      for m in list where m.kind == kind {
        let r = m.bounds.pixels(in: bounds.size)
        let a = point(m.start)
        let b = point(m.end)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if kind == .redact || kind == .pixelate {
          let pixels = SelectionGeometry.pixelRectangle(for: r, backingScale: imageScale)
          let box = pixels.applying(.init(scaleX: 1 / imageScale, y: 1 / imageScale))
          NSColor(white: 0.06, alpha: 1).setFill()
          box.fill()
          if kind == .pixelate, let image = ink.mosaic {
            NSBezierPath(rect: box).addClip()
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
          }
        } else {
          NSBezierPath(rect: crop).addClip()
          NSColor(srgbRed: m.color.red, green: m.color.green, blue: m.color.blue, alpha: 1)
            .setStroke()
          let path = kind == .rectangle ? NSBezierPath(rect: r) : NSBezierPath()
          path.lineWidth = m.lineWidth / imageScale
          path.lineJoinStyle = .round
          path.lineCapStyle = .round
          if kind == .arrow {
            path.move(to: a)
            path.line(to: b)
            let th = atan2(b.y - a.y, b.x - a.x)
            let len = max(14, m.lineWidth * 3.6) / imageScale
            for delta in [-CGFloat.pi / 6, CGFloat.pi / 6] {
              path.move(to: b)
              path.line(to: CGPoint(x: b.x - len * cos(th + delta), y: b.y - len * sin(th + delta)))
            }
          }
          path.stroke()
        }
      }
    }
    if let i = ink.selected, ink.tool == .move {
      for p in corners(ink.marks[i]) where crop.contains(p) {
        let box = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
        NSColor.white.setFill()
        box.fill()
        CaptureTheme.accentNS.setStroke()
        NSBezierPath(rect: box).stroke()
      }
    }
  }
}

extension SelectionView {
  @objc func inkTool(_ sender: NSButton) {
    let next = SelectionInk.Tool(rawValue: sender.tag)!
    if next == ink.tool && next != .move {
      inkMenu(sender)
      return
    }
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
    b.toolTip = ink.mask == .redact ? "实心遮挡" : "马赛克"
    b.setAccessibilityLabel(b.toolTip!)
    toolbar.attributes.isHidden = ink.tool == .move
    toolbar.undoInk.isEnabled = !ink.past.isEmpty
    toolbar.needsLayout = true
  }
  @objc func inkMenu(_ sender: NSButton) {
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
      item("重做　⇧⌘Z", 20, enabled: !ink.future.isEmpty)
      item("重新框选", 21)
      item("取消截图　Esc", 22)
    } else if ink.tool == .mask {
      item("像素马赛克", 10, checked: ink.mask == .pixelate)
      item("实心遮挡", 11, checked: ink.mask == .redact)
    } else {
      for (i, c) in ["朱红", "蓝色", "墨色"].enumerated() {
        item(c, i, checked: ink.color == RGBColor(hex: Self.inkColors[i]))
      }
      menu.addItem(.separator())
      for (i, w) in [2.0, 3, 5].enumerated() {
        item(["细线", "中线", "粗线"][i], i + 3, checked: ink.weight == w)
      }
    }
    menu.popUp(
      positioning: nil, at: CGPoint(x: 0, y: sender.isFlipped ? sender.bounds.maxY + 3 : -3),
      in: sender)
  }
  private static let inkColors = ["CE4138", "365BDD", "233239"]
  @objc func inkCommand(_ sender: NSMenuItem) {
    switch sender.tag {
    case 0...2: ink.color = RGBColor(hex: Self.inkColors[sender.tag])
    case 3...5: ink.weight = [2, 3, 5][sender.tag - 3]
    case 10, 11:
      ink.mask = sender.tag == 10 ? .pixelate : .redact
      if ink.mask == .pixelate { prepareMosaic() }
    case 20: travelInk(redo: true)
    case 21: redrawSelection()
    case 22: cancelSelection()
    default: preconditionFailure()
    }
    updateInkControls()
    window?.makeFirstResponder(self)
  }
}
