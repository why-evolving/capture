import AppKit
import CaptureCore

/// Only lives while the immutable crop is being read. The editable transcript and a selected
/// symbol use different text views so inspecting a code never replaces the user's corrections.
final class SelectionReader: NSView, NSTextViewDelegate {
    override var isFlipped: Bool { true }
    let editor = NSTextView(), detail = NSTextView()
    let locator = CapturePopup(frame: .zero, pullsDown: false)
    let copyButton = CapturePanelButton(caption: "复制文字", target: nil, action: nil)
    let copyAll = CapturePanelButton(caption: "复制全部（含码）", target: nil, action: nil)
    let mask = CapturePanelButton(caption: "实心遮挡", target: nil, action: nil)
    let close = CapturePanelButton(caption: "返回选区", target: nil, action: nil)
    let map: RecognitionMap
    private let status = CaptureAlignedLabel(caption: "")
    private let clipboard: NSPasteboard
    private let content: RecognizedContent
    private let ranges: [NSRange]
    private var corrected = false
    private var focused: Int?
    private let preferred: CGRect
    private var updating = false
    private var selected: RecognizedLine? { focused.map { map.items[$0] } }
    var onClose: (() -> Void)?
    var onCopied: (() -> Void)?
    var onMask: ((UnitRect) -> Bool)?

    init(content: RecognizedContent, crop: CGRect, area: CGRect, clipboard: NSPasteboard) {
        self.clipboard = clipboard
        self.content = content
        map = RecognitionMap(items: content.regions, crop: crop, area: area)
        var offset = 0
        ranges = content.lines.map { item in
            let range = NSRange(location: offset, length: item.text.utf16.count)
            offset += range.length + 1
            return range
        }
        let width = min(368, area.width - 16), height = min(content.lines.isEmpty ? 248 : 306, area.height - 16)
        let box = Self.position(near: crop, size: CGSize(width: width, height: height), in: area)
        preferred = box
        super.init(frame: box)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.borderWidth = 1
        map.reader = self
        let title = CaptureAlignedLabel(caption: content.lines.isEmpty ? "识别二维码" : "提取文字")
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.frame = CGRect(x: 16, y: 8, width: 92, height: 28)
        addSubview(title)
        let counts = [content.lines.isEmpty ? nil : "\(content.lines.count) 行",
                      content.symbols.isEmpty ? nil : "\(content.symbols.count) 个二维码"].compactMap { $0 }
        let summary = CaptureAlignedLabel(caption: "本机识别  ·  " + counts.joined(separator: "  ·  "))
        summary.font = .systemFont(ofSize: 11.5)
        summary.textColor = .secondaryLabelColor
        summary.alignment = .right
        summary.frame = CGRect(x: 110, y: 8, width: width - 126, height: 28)
        addSubview(summary)
        locator.frame = CGRect(x: 12, y: 42, width: width - 116, height: 32)
        locator.setAccessibilityLabel("定位文字行或二维码")
        locator.toolTip = "Tab 定位下一项 · ⇧Tab 上一项"
        locator.target = self; locator.action = #selector(selectItem)
        locator.menu?.autoenablesItems = false
        if !content.lines.isEmpty { locator.addItem(withTitle: "正文 · 可在图上点选") }
        for (i, item) in map.items.enumerated() {
            locator.addItem(withTitle: item.isCode ? item.codeName : "第 \(i + 1) 行  ·  \(item.text.prefix(32))")
        }
        addSubview(locator)
        mask.frame = CGRect(x: width - 96, y: 42, width: 84, height: 32)
        mask.toolTip = "实心遮挡这一项（⌥↩），不复制，可撤销"
        mask.target = self; mask.action = #selector(redact)
        addSubview(mask)
        for field in [editor, detail] {
            let scroll = NSScrollView(frame: CGRect(x: 12, y: 84, width: width - 24, height: height - 164))
            scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
            scroll.wantsLayer = true; scroll.layer?.cornerRadius = 9
            field.frame = CGRect(origin: .zero, size: scroll.contentSize)
            field.isRichText = false
            field.isEditable = field === editor
            field.allowsUndo = field === editor
            field.isVerticallyResizable = true
            field.autoresizingMask = [.width]
            field.textContainer?.widthTracksTextView = true
            field.textContainerInset = CGSize(width: 6, height: 9)
            field.font = .systemFont(ofSize: 14)
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 4
            field.defaultParagraphStyle = paragraph
            field.setAccessibilityLabel(field === editor ? "识别文字，可校对或选择片段" : "二维码内容")
            scroll.documentView = field
            scroll.isHidden = field === detail
            addSubview(scroll)
        }
        editor.string = content.text
        status.font = .systemFont(ofSize: 11.5)
        status.textColor = .secondaryLabelColor
        status.frame = CGRect(x: 16, y: height - 78, width: width - 32, height: 28)
        addSubview(status)
        close.frame = CGRect(x: 12, y: height - 44, width: 82, height: 32)
        close.toolTip = "返回选区（Esc）"
        close.target = self; close.action = #selector(returnToSelection)
        copyButton.frame = CGRect(x: width - 102, y: height - 44, width: 90, height: 32)
        copyButton.primary = true
        copyButton.target = self; copyButton.action = #selector(copyResult)
        copyAll.isHidden = content.codes.isEmpty || (content.lines.isEmpty && content.codes.count <= 1)
        if content.lines.isEmpty { copyAll.title = "复制全部码" }
        copyAll.frame = CGRect(x: max(100, width - 236), y: height - 44, width: min(126, width - 210), height: 32)
        copyAll.target = self; copyAll.action = #selector(copyEverything)
        for button in [close, copyAll, copyButton] { addSubview(button) }
        editor.delegate = self; detail.delegate = self
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func position(near rect: CGRect, size: CGSize, in area: CGRect) -> CGRect {
        if rect.maxX + size.width + 20 <= area.maxX || rect.minX >= size.width + 20 {
            let x = rect.maxX + size.width + 20 <= area.maxX ? rect.maxX + 12 : rect.minX - size.width - 12
            return CGRect(origin: CGPoint(x: x, y: min(max(8, rect.minY), area.maxY - size.height - 8)), size: size)
        }
        return SelectionGeometry.toolbarFrame(for: rect, size: size, in: area)
    }
    func begin() {
        if content.lines.isEmpty { focus(0, explicit: false) }
        else { focus(nil) }
    }
    func invalidate() {
        onClose = nil; onCopied = nil; onMask = nil
        map.removeFromSuperview()
        removeFromSuperview()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = CaptureTheme.chromeNS.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !updating else { return }
        if notification.object as? NSTextView === editor, !corrected,
           !editor.hasMarkedText(), editor.string == content.text {
            // A partial selection within a different row must not redact the previous row.
            let range = editor.selectedRange()
            let row = range.length > 0 ? ranges.firstIndex { NSIntersectionRange($0, range) == range } : nil
            if row != focused {
                focused = row
                locator.selectItem(at: (row ?? -1) + 1)
                // Never move the text view while someone is dragging a selection in it.
                map.isHidden = row.map { frame.intersects(map.boxes[$0]) } ?? false
                map.select(row)
            }
        }
        sync()
    }
    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === editor else { return }
        corrected = true
        map.isHidden = true
        focused = nil
        locator.selectItem(at: 0)
        locator.item(at: 0)?.title = "已校对的正文"
        for index in ranges.indices { locator.item(at: index + 1)?.isEnabled = false }
        sync()
    }
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): return step(1)
        case #selector(NSResponder.insertBacktab(_:)): return step(-1)
        case #selector(NSResponder.cancelOperation(_:)): dismiss(); return true
        default: return false
        }
    }
    @discardableResult func step(_ delta: Int) -> Bool {
        guard !corrected, !editor.hasMarkedText(), !map.items.isEmpty else { return false }
        let current = focused ?? (delta > 0 ? -1 : 0)
        focus((current + delta + map.items.count) % map.items.count)
        return true
    }
    @objc private func selectItem() {
        let index = locator.indexOfSelectedItem - (content.lines.isEmpty ? 0 : 1)
        focus(index < 0 ? nil : index)
    }
    func focus(_ index: Int?, explicit: Bool = true) {
        guard !editor.hasMarkedText(), let window else { return }
        if let index, !map.items.indices.contains(index) || (corrected && index < ranges.count) { return }
        updating = true
        defer { updating = false }
        focused = index
        let symbol = selected?.isCode == true
        locator.selectItem(at: (index ?? -1) + (content.lines.isEmpty ? 0 : 1))
        detail.enclosingScrollView?.isHidden = !symbol
        editor.enclosingScrollView?.isHidden = symbol
        let target = symbol ? detail : editor
        if symbol { detail.string = selected?.displayText ?? "" }
        window.makeFirstResponder(target)
        let range = index.flatMap { ranges.indices.contains($0) ? ranges[$0] : nil } ?? NSRange(location: 0, length: 0)
        target.setSelectedRange(range); target.scrollRangeToVisible(range)
        locate(explicit ? index : nil)
        sync()
    }
    private func locate(_ index: Int?) {
        guard !corrected else { return }
        var next = preferred
        if let index {
            let rect = map.boxes[index].insetBy(dx: -3, dy: -3)
            if next.intersects(rect) {
                let room = max(rect.minY - map.bounds.minY, map.bounds.maxY - rect.maxY) - 20
                let height = min(preferred.height, max(212, floor(room)))
                let alternative = Self.position(near: rect, size: CGSize(width: preferred.width, height: height), in: map.bounds)
                if !rect.intersects(alternative) { next = alternative }
            }
            // At extreme sizes only the results list may fit. Do not present a
            // misleading partial outline behind the floating panel.
            map.isHidden = next.intersects(rect)
        } else { map.isHidden = false }
        if frame != next {
            frame = next
            for field in [editor, detail] {
                field.enclosingScrollView?.frame.size.height = max(1, next.height - 164)
            }
            status.frame.origin.y = next.height - 78
            for button in [close, copyButton, copyAll] { button.frame.origin.y = next.height - 44 }
            if editor.enclosingScrollView?.isHidden == false { editor.scrollRangeToVisible(editor.selectedRange()) }
        }
        map.select(index)
    }
    private func sync() {
        let symbol = selected?.isCode == true
        let field = symbol ? detail : editor
        let fragment = field.selectedRange().length > 0
        let valid = symbol ? selected?.text.isEmpty == false && selected?.hidden == false : !editor.string.isEmpty
        copyButton.title = fragment && valid ? "复制选中" : (symbol ? "复制码" : "复制文字")
        copyButton.isEnabled = valid
        mask.isEnabled = selected != nil && !corrected
        if corrected { status.stringValue = "正文已校对，已停用图上定位与遮挡" }
        else if symbol { status.stringValue = valid ? "仅复制内容，不自动打开链接" : "仅显示位置 · 请确认整个码已被遮挡" }
        else if focused != nil {
            status.stringValue = map.isHidden ? "空间有限，已切到列表  ·  Tab 切换" : "Tab 切换  ·  ⌥↩ 遮挡  ·  ⌘C 复制"
        } else { status.stringValue = "在图上点选或按 Tab 定位，也可直接校对正文" }
    }
    @objc private func returnToSelection() { onClose?() }
    @objc func dismiss() {
        if map.picked != nil, !corrected {
            if content.lines.isEmpty { map.select(nil) } else { focus(nil) }
        } else { onClose?() }
    }
    @objc func redact() {
        guard !corrected, let item = selected else { return }
        if onMask?(item.protectionBounds) != true { status.stringValue = "无法添加遮挡，请返回选区检查标记数量" }
    }
    @objc func copyResult() {
        guard copyButton.isEnabled, !editor.hasMarkedText() else { return }
        let field = selected?.isCode == true ? detail : editor
        let range = field.selectedRange()
        send(range.length > 0 ? (field.string as NSString).substring(with: range) : field.string)
    }
    @objc private func copyEverything() {
        guard !copyAll.isHidden else { return }
        send(([editor.string] + content.codes).filter { !$0.isEmpty }.joined(separator: "\n"))
    }
    func send(_ text: String) {
        guard superview != nil, let onCopied, !editor.hasMarkedText() else { return }
        do { try copySelectionText(text, to: clipboard); onCopied() }
        catch { status.stringValue = "未复制，请检查文字后重试" }
    }
}

/// Draw a single hover target over the frozen image. The panel always supplies a keyboard
/// alternative, including when a tiny crop or an edge leaves no room for the floating action.
final class RecognitionMap: NSView {
    override var isFlipped: Bool { true }
    weak var reader: SelectionReader?
    let items: [RecognizedLine]
    let boxes: [CGRect]
    private(set) var picked: Int?
    private(set) var hover: Int?
    let action = CapturePanelButton(caption: "复制这行", target: nil, action: nil)
    init(items: [RecognizedLine], crop: CGRect, area: CGRect) {
        self.items = items
        boxes = items.map { $0.bounds.pixels(in: crop.size).offsetBy(dx: crop.minX, dy: crop.minY) }
        super.init(frame: area)
        action.isHidden = true
        action.primary = true
        action.target = self; action.action = #selector(copyHere)
        addSubview(action)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let index = boxes.firstIndex(where: { $0.contains(point) }) { reader?.focus(index) }
        else if picked != nil { reader?.dismiss() }
    }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard action.isHidden || !action.frame.insetBy(dx: -10, dy: -10).contains(point) else { return }
        let next = reader?.frame.contains(point) == true ? nil : boxes.firstIndex { $0.insetBy(dx: -2, dy: -2).contains(point) }
        if next != hover {
            hover = next
            if hover == nil { NSCursor.arrow.set() } else { NSCursor.pointingHand.set() }
            updateHighlight()
        }
    }
    func select(_ index: Int?) {
        picked = index; hover = nil
        updateHighlight()
    }
    private func updateHighlight() {
        action.isHidden = true
        needsDisplay = true
        guard let i = hover ?? picked, let reader, !items[i].text.isEmpty, !items[i].hidden else { return }
        let rect = boxes[i]
        let side = min(max(4, rect.midX - 40), bounds.maxX - 84)
        let candidates = [CGPoint(x: rect.maxX + 9, y: rect.midY - 15),
                          CGPoint(x: rect.minX - 89, y: rect.midY - 15),
                          CGPoint(x: side, y: rect.minY - 39), CGPoint(x: side, y: rect.maxY + 9)]
        if let frame = candidates.map({ CGRect(origin: $0, size: CGSize(width: 80, height: 30)).integral })
            .first(where: { bounds.insetBy(dx: 3, dy: 3).contains($0) && !reader.frame.intersects($0) &&
                !boxes.contains(where: $0.intersects) }) {
            action.frame = frame
            action.title = items[i].isCode ? "复制码" : "复制这行"
            action.isHidden = false
        }
    }
    @objc private func copyHere() {
        if !isHidden, let i = hover ?? picked, !action.isHidden { reader?.send(items[i].text) }
    }
    override func draw(_ dirtyRect: CGRect) {
        guard let i = hover ?? picked else { return }
        let path = NSBezierPath(roundedRect: boxes[i].insetBy(dx: -2, dy: -2), xRadius: 4, yRadius: 4)
        CaptureTheme.accentNS.withAlphaComponent(0.13).setFill(); path.fill()
        CaptureTheme.accentNS.setStroke(); path.lineWidth = 1.5; path.stroke()
    }
}
