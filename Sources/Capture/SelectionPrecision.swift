import AppKit
import CaptureCore

final class SelectionGrip: NSView {
    override var mouseDownCanMoveWindow: Bool { false }
    var onMove: ((CGPoint) -> Void)?
    private var anchor: CGPoint?
    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "拖动工具栏 · 双击还原"
        setAccessibilityLabel("移动工具栏")
    }
    required init?(coder: NSCoder) { nil }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) {
        guard event.clickCount != 2 else {
            (superview?.superview as? SelectionView)?.resetToolbarPosition()
            return
        }
        anchor = event.locationInWindow
        NSCursor.closedHand.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let anchor, let toolbar = superview else { return }
        let p = event.locationInWindow
        onMove?(CGPoint(x: toolbar.frame.minX + p.x - anchor.x, y: toolbar.frame.minY + anchor.y - p.y))
        self.anchor = p
    }
    override func mouseUp(with event: NSEvent) { anchor = nil; NSCursor.openHand.set() }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.secondaryLabelColor.setFill()
        for dx: CGFloat in [-2.5,2.5] {
            for dy: CGFloat in [-5,0,5] {
                NSBezierPath(ovalIn: CGRect(x: bounds.midX+dx-1, y: bounds.midY+dy-1, width: 2, height: 2)).fill()
            }
        }
    }
}

final class PixelSizePanel: NSView, NSTextFieldDelegate {
    override var isFlipped: Bool { true }
    let w = CapturePanelField(input: ""), h = CapturePanelField(input: "")
    let ratio = CaptureNativeSegments(items: ["自由","1:1","4:3","16:9","9:16"], target: nil, action: nil)
    let repeatSize = NSButton(checkboxWithTitle: "下次拖选沿用此尺寸", target: nil, action: nil)
    let status = NSTextField(labelWithString: "")
    let fit = CapturePanelButton(caption: "贴合内容", target: nil, action: nil)
    private(set) var proposal: FitPreview?
    private var analysis: Task<Void, Never>?
    let apply = CapturePanelButton(caption: "应用", target: nil, action: nil)
    var onDone: ((CGRect?, CapturePixelSize?) -> Void)?
    private let frameSource: FrozenFrame
    private let selection: CGRect
    init(_ frame: FrozenFrame, selection: CGRect, fixed: Bool, marked: Bool = false) {
        frameSource = frame
        self.selection = selection
        super.init(frame: CGRect(x: 0, y: 0, width: 304, height: 224))
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        let size = SelectionGeometry.pixelSize(for: selection, backingScale: frame.scale)
        let title = NSTextField(labelWithString: "选区尺寸 · 像素")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let times = NSTextField(labelWithString: "×")
        times.alignment = .center
        let cancel = CapturePanelButton(caption: "取消", target: self, action: #selector(dismiss))
        cancel.quiet = true
        apply.primary = true; apply.target = self; apply.action = #selector(submit)
        w.stringValue = String(Int(size.width)); h.stringValue = String(Int(size.height))
        w.setAccessibilityLabel("像素宽度"); h.setAccessibilityLabel("像素高度")
        w.delegate = self; h.delegate = self
        w.nextKeyView = h; h.nextKeyView = ratio
        for input in [w,h] { input.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular) }
        ratio.selectedSegment = 0; ratio.target = self; ratio.action = #selector(changeRatio)
        ratio.setAccessibilityLabel("截图比例")
        repeatSize.state = fixed ? .on : .off
        repeatSize.font = .systemFont(ofSize: 12)
        fit.target = self; fit.action = #selector(findFit)
        fit.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: nil)
        fit.imagePosition = .imageLeading; fit.imageHugsTitle = true
        fit.isEnabled = !fixed && !marked
        fit.toolTip = marked ? "移除标记后再贴合" : (fixed ? "请先关闭固定尺寸" : "识别粗框内的单个气泡、卡片或按钮，先预览再采用")
        status.font = .systemFont(ofSize: 11)
        resetStatus()
        func put(_ v: NSView, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            addSubview(v); v.frame = CGRect(x: x, y: y, width: width, height: height)
        }
        put(title,16,13,272,19)
        put(w,16,40,123,30); put(times,139,45,26,20); put(h,165,40,123,30)
        put(ratio,16,80,272,30)
        put(repeatSize,15,120,274,22)
        put(status,16,149,272,18)
        put(fit,16,179,106,30); put(cancel,144,179,66,30); put(apply,218,179,70,30)
        updateSurface()
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateSurface() }
    private func updateSurface() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = CaptureTheme.chromeNS.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
    private func resetStatus() {
        status.stringValue = "当前显示器上限：\(frameSource.image.width) × \(frameSource.image.height) px"
        status.textColor = .secondaryLabelColor
    }
    func controlTextDidChange(_ notification: Notification) { link(fromWidth: notification.object as? NSTextField === w) }
    @objc private func changeRatio() { link(fromWidth: true) }
    private func link(fromWidth: Bool) {
        resetStatus()
        guard (1...4).contains(ratio.selectedSegment),
              let value = Int((fromWidth ? w : h).stringValue), (1...32768).contains(value) else { return }
        let factor = [1.0,1,4.0/3,16.0/9,9.0/16][ratio.selectedSegment]
        (fromWidth ? h : w).stringValue = String(Int((fromWidth ? Double(value)/factor : Double(value)*factor).rounded()))
    }
    @objc private func findFit() {
        guard fit.isEnabled, analysis == nil, let parent = superview else { return }
        let originalSize = SelectionGeometry.pixelSize(for: selection, backingScale: frameSource.scale)
        guard repeatSize.state == .off, ratio.selectedSegment == 0,
              Int(w.stringValue) == Int(originalSize.width), Int(h.stringValue) == Int(originalSize.height) else {
            status.stringValue = "请先还原尺寸、取消固定并选择自由比例"
            status.textColor = .systemOrange
            return
        }
        window?.makeFirstResponder(parent)
        for control in [fit, w, h, ratio, repeatSize, apply] as [NSControl] { control.isEnabled = false }
        status.stringValue = "正在分析框内边界…"; status.textColor = .secondaryLabelColor
        let source = frameSource, crop = selection
        analysis = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try ContentFit.proposal(in: source, selection: crop) }
            let box = try? await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard let self, !Task.isCancelled, let parent = self.superview, self.window != nil else { return }
            self.analysis = nil
            self.fit.state = .off
            for control in [self.fit, self.w, self.h, self.ratio, self.repeatSize, self.apply] as [NSControl] { control.isEnabled = true }
            guard let box else {
                self.status.stringValue = "边界不明确，已保留原框。请单独框住目标。"
                self.status.textColor = .secondaryLabelColor
                return
            }
            let preview = FitPreview(frame: parent.bounds, candidate: box, original: crop, scale: source.scale)
            preview.accept = { [weak self] in self?.submit() }
            preview.cancel = { [weak self] in self?.dismiss() }
            self.proposal = preview
            self.isHidden = true
            parent.addSubview(preview)
            self.window?.defaultButtonCell = preview.apply.cell as? NSButtonCell
            self.window?.makeFirstResponder(parent)
        }
    }
    func stopFit() {
        analysis?.cancel(); analysis = nil
        proposal?.removeFromSuperview(); proposal = nil
    }
    @objc func submit() {
        guard analysis == nil else { return }
        if let proposal { onDone?(proposal.candidate, nil); return }
        let size = CapturePixelSize(Int(w.stringValue) ?? 0, Int(h.stringValue) ?? 0)
        guard let rect = size.rectangle(at: selection.origin, in: frameSource) else {
            status.textColor = .systemRed
            status.stringValue = "请输入 \(Int(ceil(3 * frameSource.scale))) px 到 \(frameSource.image.width) × \(frameSource.image.height) px 之间的尺寸"
            return
        }
        onDone?(rect, repeatSize.state == .on ? size : nil)
    }
    @objc func dismiss() { onDone?(nil,nil) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if textView.hasMarkedText() { return false }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { submit(); return true }
        return false
    }
    override func mouseDown(with event: NSEvent) {}
}

final class PixelLens: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private(set) var point = CGPoint.zero
    private(set) var hex: String?
    private var grid: NSImage?
    private var gridFrame = CGRect.zero
    private var coordinates = "", rgb = ""
    private let side: CGFloat = 11, step: CGFloat = 8

    func show(at point: CGPoint, source: FrozenFrame, in view: SelectionView) {
        self.point = point
        guard view.bounds.contains(point) else { isHidden = true; return }
        let obstacles = view.subviews.filter { $0 !== self && !$0.isHidden }.map(\.frame)
            + SelectionHandle.allCases.map { CGRect(origin: $0.point(in: view.rectangle), size: .zero).insetBy(dx: -8, dy: -8) }
        guard let box = SelectionGeometry.loupe(at: point, in: view.bounds, avoiding: obstacles) else { isHidden = true; return }
        frame = box
        let x = floor(point.x * source.scale), y = floor(point.y * source.scale)
        let area = CGRect(x: x-5, y: y-5, width: side, height: side)
        let size = CGSize(width: source.image.width, height: source.image.height)
        let clipped = area.intersection(CGRect(origin: .zero, size: size))
        coordinates = "X \(Int(x))   Y \(Int(y))"
        grid = nil; hex = nil; rgb = ""
        isHidden = false; needsDisplay = true
        // Protect the entire grid, including neighboring pixels on the other side of a mask edge.
        guard !view.ink.marks.contains(where: { m in
            guard m.kind.isMask else { return false }
            let radius = m.isBrush ? m.lineWidth + 2 : 1
            return area.intersects(m.bounds.pixels(in: size).insetBy(dx: -radius, dy: -radius))
        }), let crop = source.image.cropping(to: clipped),
           let pixel = source.image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
           let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
           let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return }
        ctx.draw(pixel, in: CGRect(x: 0,y: 0,width: 1,height: 1))
        hex = String(format: "#%02X%02X%02X", p[0], p[1], p[2])
        rgb = "RGB \(p[0]) \(p[1]) \(p[2])"
        grid = NSImage(cgImage: crop, size: clipped.size)
        gridFrame = CGRect(x: 52+(clipped.minX-area.minX)*step, y: 9+(clipped.minY-area.minY)*step,
                           width: clipped.width*step, height: clipped.height*step)
    }
    override func draw(_ dirtyRect: NSRect) {
        CaptureTheme.chromeNS.setFill()
        let plate = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 12, yRadius: 12)
        plate.fill(); NSColor.separatorColor.setStroke(); plate.stroke()
        NSGraphicsContext.current?.imageInterpolation = .none
        grid?.draw(in: gridFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        let lines = NSBezierPath()
        for i in 0...11 {
            let d = CGFloat(i)*step
            lines.move(to: CGPoint(x: 52+d,y: 9)); lines.line(to: CGPoint(x: 52+d,y: 97))
            lines.move(to: CGPoint(x: 52,y: 9+d)); lines.line(to: CGPoint(x: 140,y: 9+d))
        }
        NSColor.gray.withAlphaComponent(0.32).setStroke(); lines.lineWidth = 0.5; lines.stroke()
        let center = NSBezierPath(rect: CGRect(x:92,y:49,width:8,height:8))
        for point in [CGPoint(x:96,y:49), CGPoint(x:96,y:57), CGPoint(x:92,y:53), CGPoint(x:100,y:53)] {
            center.move(to: point); center.line(to: CGPoint(x: 96+4*(point.x-96), y: 53+4*(point.y-53)))
        }
        NSColor.white.setStroke(); center.lineWidth = 3; center.stroke()
        NSColor.black.setStroke(); center.lineWidth = 1; center.stroke()
        func caption(_ text: String, _ y: CGFloat, _ primary: Bool) {
            let attr: [NSAttributedString.Key:Any] = [.font:NSFont.monospacedSystemFont(ofSize: primary ? 11 : 10, weight: .medium),
                                                      .foregroundColor:primary ? NSColor.labelColor : NSColor.secondaryLabelColor]
            (text as NSString).draw(at: CGPoint(x: (bounds.width-(text as NSString).size(withAttributes:attr).width)/2, y:y), withAttributes:attr)
        }
        caption(coordinates,99,false)
        caption(hex.map { $0+" · "+rgb } ?? "已遮挡 · 不取色",115,true)
        caption("C 复制色值",132,false)
    }
}

/// This overlay owns the pointer only while previewing. Nothing in the crop is committed
/// until the user clicks inside the dashed frame or presses Return.
final class FitPreview: NSView {
    let candidate: CGRect
    private let original: CGRect
    var accept: (() -> Void)?
    var cancel: (() -> Void)?
    let apply = CapturePanelButton(caption: "采用 ↵", target: nil, action: nil)
    let back = CapturePanelButton(caption: "保留原框", target: nil, action: nil)
    private let bar = NSView()
    override var isFlipped: Bool { true }
    init(frame: CGRect, candidate: CGRect, original: CGRect, scale: CGFloat) {
        self.candidate = candidate; self.original = original
        super.init(frame: frame)
        let size = SelectionGeometry.pixelSize(for: candidate, backingScale: scale)
        let label = CaptureAlignedLabel(caption: "贴合  \(Int(size.width)) × \(Int(size.height)) px")
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        let width = min(326, frame.width - 16)
        let x = min(max(8, candidate.midX - width/2), frame.width - width - 8)
        let anchor = original.maxY + 64 <= frame.height || original.minY >= 64 ? original : candidate
        let y = anchor.maxY + 64 <= frame.height ? anchor.maxY + 12 : max(8, anchor.minY - 56)
        bar.frame = CGRect(x: x.rounded(), y: y.rounded(), width: width, height: 44)
        bar.wantsLayer = true; bar.layer?.cornerRadius = 12; bar.layer?.borderWidth = 1
        label.frame = CGRect(x: 14, y: 6, width: width - 180, height: 32)
        back.frame = CGRect(x: width - 164, y: 6, width: 82, height: 32)
        apply.frame = CGRect(x: width - 76, y: 6, width: 70, height: 32)
        apply.primary = true; apply.target = self; apply.action = #selector(confirm)
        apply.setAccessibilityLabel("采用贴合范围")
        back.target = self; back.action = #selector(reject)
        back.toolTip = "放弃贴合（Esc）"
        bar.addSubview(label); bar.addSubview(back); bar.addSubview(apply)
        addSubview(bar)
        syncSurface()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); syncSurface() }
    private func syncSurface() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            bar.layer?.backgroundColor = CaptureTheme.chromeNS.cgColor
            bar.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
    @objc private func confirm() { accept?() }
    @objc private func reject() { cancel?() }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow); addCursorRect(candidate, cursor: .pointingHand)
    }
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        guard !bar.frame.contains(p) else { return }
        if candidate.contains(p) { confirm() } else { reject() }
    }
    override func draw(_ dirtyRect: NSRect) {
        let shade = NSBezierPath(rect: original); shade.appendRect(candidate); shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.28).setFill(); shade.fill()
        let path = NSBezierPath(rect: candidate)
        NSColor.white.setStroke(); path.lineWidth = 3; path.stroke()
        CaptureTheme.accentNS.setStroke(); path.lineWidth = 2; path.setLineDash([7, 4], count: 2, phase: 0); path.stroke()
    }
}
