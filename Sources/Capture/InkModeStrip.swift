import AppKit
import CaptureCore

/// Reuses the same focusable buttons across mode changes. The first row is
/// always the effect; drawing method and strength appear only when relevant.
final class InkModeStrip: NSView {
  enum Command: Equatable {
    case kind(AnnotationKind), brush(Bool), width(Double), blur(Double), opacity(Double), flip, privacy
  }
  private struct Choice {
    let title: String, command: Command, help: String
    var selected: Bool
    init(_ title: String, _ command: Command, _ help: String, _ selected: Bool = false) {
      self.title = title; self.command = command; self.help = help; self.selected = selected
    }
  }
  private var choices = [Choice]()
  private(set) var buttons = [CapturePanelButton]()
  weak var owner: SelectionView?
  override var isFlipped: Bool { true }
  override func mouseDown(with event: NSEvent) {}

  func button(_ command: Command) -> CapturePanelButton? {
    choices.firstIndex(where: { $0.command == command }).map { buttons[$0] }
  }
  @objc private func choose(_ button: NSButton) {
    let command = choices[button.tag].command
    if case .kind(let kind) = command, kind.isMask {
      (superview as? InkQuickBar)?.onMask?(kind)
    } else { owner?.applyInkMode(command) }
  }
  private func row(_ groups: [[Choice]], at y: CGFloat) {
    let groups = groups.filter { !$0.isEmpty }
    let cells = groups.flatMap { $0 }
    guard !cells.isEmpty else { return }
    let spacing = CGFloat(2 * (cells.count - 1) + 8 * (groups.count - 1))
    let widths = cells.map { max(30, CGFloat($0.title.count) * 12 + 12) }
    let extra = floor((bounds.width - 12 - spacing - widths.reduce(0,+)) / CGFloat(cells.count))
    var x: CGFloat = 6
    var i = 0
    for group in groups {
      for choice in group {
        if choices.count == buttons.count {
          let b = CapturePanelButton(caption:"", target:self, action:#selector(choose(_:)))
          b.quiet = true; b.tag = buttons.count
          b.font = .systemFont(ofSize:12, weight:.medium)
          buttons.append(b); addSubview(b)
        }
        let b = buttons[choices.count]
        if case .width(let diameter) = choice.command {
          b.title = ""
          b.image = InkAppearancePanel.sample(width: diameter / 4, color: .labelColor, circle: false)
          b.imagePosition = .imageOnly
        } else {
          b.title = choice.title
          b.image = nil
          b.imagePosition = .noImage
        }
        b.toolTip = choice.help
        b.setAccessibilityLabel(choice.help)
        b.state = choice.selected ? .on : .off
        b.setAccessibilityValue(choice.selected ? "已选中" : "")
        b.isHidden = false
        b.frame = CGRect(x:x, y:y+6, width:widths[i]+extra, height:30)
        choices.append(choice)
        x = b.frame.maxX + 2
        i += 1
      }
      x += 8
    }
  }

  func show(_ kind: AnnotationKind, in view: SelectionView) {
    owner = view
    let ink = view.ink
    let object = ink.selected.map { ink.marks[$0] }
    choices.removeAll(keepingCapacity:true)
    if kind.isMask {
      let brush = object?.isBrush ?? ink.brush
      let diameter = object.map { $0.lineWidth / (view.frozenFrame?.scale ?? 1) } ?? ink.brushWidth
      let blur = object?.effectiveBlur ?? ink.blurRadius
      row([[
        Choice("实心",.kind(.redact),"实心遮挡 · 隐私推荐",kind == .redact),
        Choice("像素化",.kind(.pixelate),"像素化 · 隐私建议选实心",kind == .pixelate),
        Choice("模糊",.kind(.blur),"模糊 · 隐私建议选实心",kind == .blur)
      ],[Choice("查找敏感信息",.privacy,"在本机查找敏感信息")]],at:0)
      let method = [Choice("框选",.brush(false),"框选遮挡", !brush), Choice("涂抹",.brush(true),"涂抹遮挡",brush)]
      let width = [("细",10.0),("中",20.0),("粗",36.0)].map {
        Choice($0.0,.width($0.1),"笔宽 \(Int($0.1)) pt",diameter == $0.1)
      }
      let strength = [("弱",6.0),("中",12.0),("强",24.0)].map {
        Choice($0.0,.blur($0.1),"模糊强度 · " + $0.0, blur == $0.1)
      }
      row([object == nil ? method : [], brush ? width : [], kind == .blur ? strength : []],at:36)
    } else if kind == .highlight || kind == .spotlight {
      row([[Choice("荧光笔",.kind(.highlight),"荧光笔 · 半透明色块",kind == .highlight),
            Choice("聚光",.kind(.spotlight),"聚光 · 压暗周边",kind == .spotlight)]],at:0)
    } else if kind.isText {
      let modes = [Choice("文字",.kind(.text),"添加文字",kind == .text),
                   Choice("标签",.kind(.callout),"添加定位标签",kind == .callout),
                   Choice("水印",.kind(.watermark),"添加文字水印",kind == .watermark)]
      let opacity = [0.25,0.45,0.75].map {
        Choice("\(Int(100*$0))%",.opacity($0),"水印不透明度 \(Int(100*$0))%",(object?.effectiveOpacity ?? ink.opacity) == $0)
      }
      let flip = [Choice("翻向",.flip,"翻转标签方向，定位点不变")]
      row([object == nil ? modes : [], kind == .watermark ? opacity : [],
           kind == .callout && object != nil ? flip : []],at:0)
    }
    for b in buttons.dropFirst(choices.count) { b.isHidden = true }
  }
}

extension SelectionView {
  func applyInkMode(_ command: InkModeStrip.Command) {
    outputError = nil
    if command == .privacy { inspectPrivacy(); return }
    if let i = ink.selected, let frame = frozenFrame {
      ink.before = inkState
      switch command {
      case .kind(let kind): ink.marks[i].kind = kind
      case .width(let width): ink.marks[i].lineWidth = width * frame.scale
      case .blur(let radius): ink.marks[i].blurRadius = radius
      case .opacity(let opacity): ink.marks[i].opacity = opacity
      case .flip:
        let crop = UnitRect(x:rectangle.minX/bounds.width, y:rectangle.minY/bounds.height,
                            width:rectangle.width/bounds.width, height:rectangle.height/bounds.height)
        if !ink.marks[i].flipCallout(in:crop) { outputError = "另一侧空间不足，请先把标签移向中间" }
      default: break
      }
      recordInkStep()
    } else {
      switch command {
      case .kind(let kind) where kind.isText: ink.textKind = kind
      case .kind(let kind): ink.emphasis = kind
      case .brush(let on): ink.brush = on
      case .width(let width): ink.brushWidth = width
      case .blur(let radius): ink.blurRadius = radius
      case .opacity(let opacity): ink.opacity = opacity
      default: break
      }
    }
    refresh()
    window?.makeFirstResponder(self)
  }
}
