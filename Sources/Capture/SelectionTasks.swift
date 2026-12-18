import AppKit
import CaptureCore

/// Only the initial choice is shared across screens. Once locked, the crop
/// belongs to one view. Switching to live capture requires a separate commit.
enum SelectionTask: Int, CaseIterable {
    case image, text, scroll, recording
    var title: String { ["截图", "提取文字", "长截图", "录屏"][rawValue] }
    var symbol: String { ["crop", "text.viewfinder", "scroll", "video"][rawValue] }
}

final class SelectionTaskBar: NSView {
    override var isFlipped: Bool { true }
    let buttons = SelectionTask.allCases.map { task in
        let button = CapturePanelButton(caption: task.title, target: nil, action: nil)
        button.tag = task.rawValue
        button.quiet = true
        button.image = NSImage(systemSymbolName: task.symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.setAccessibilityLabel(task.title)
        button.toolTip = task.title + "  " + String(task.rawValue + 1)
        return button
    }
    let back = CapturePanelButton(caption: "返回截图", target: nil, action: nil)
    let start = CapturePanelButton(caption: "开始长截图 ↵", target: nil, action: nil)
    let warning = CaptureAlignedLabel(caption: "开始后恢复实时画面")
    override init(frame: CGRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 0.7
        start.primary = true
        warning.font = .systemFont(ofSize: 12, weight: .medium)
        warning.alignment = .center
        back.toolTip = "返回原选区（Esc）"
        start.toolTip = "恢复实时画面，手动上下滚动或选择自动下滚"
        for b in buttons + [back,start] { addSubview(b) }
        addSubview(warning)
        isHidden = true
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = CaptureTheme.chromeNS.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
    func show(_ task: SelectionTask, in area: CGRect, selection: CGRect?) {
        isHidden = false
        let width = min(366,area.width-16)
        if let selection {
            frame = SelectionGeometry.toolbarFrame(for: selection, size: CGSize(width: width, height: 44), in: area)
        } else {
            frame = CGRect(x: floor(area.midX-width/2), y: 34, width: width, height: 44)
        }
        var x: CGFloat = 6
        let unit = (width - 2*6 - 3*4) / 4
        for button in buttons {
            button.isHidden = selection != nil
            button.state = task.rawValue == button.tag ? .on : .off
            button.setAccessibilityValue(button.state == .on ? "已选中" : "未选中")
            // Round shared edges, not individual widths, so narrow panels keep both margins.
            let end = x + unit + [-9, 15, 3, -9][button.tag]
            button.frame = CGRect(x: x.rounded(), y: 6, width: end.rounded() - x.rounded(), height: 32)
            x = end + 4
        }
        for v in [back,warning,start] as [NSView] { v.isHidden = selection == nil }
        back.frame = CGRect(x: 6, y: 6, width: 76, height: 32)
        warning.frame = CGRect(x: 86, y: 6, width: width-204, height: 32)
        start.frame = CGRect(x: width-114, y: 6, width: 108, height: 32)
    }
}

extension ScreenSelection {
    /// Both text actions recognize the same flattened, privacy-masked crop.
    func recognizeCrop() async throws -> RecognizedContent {
        guard let frame = frozenFrame else { throw CaptureFailure.invalidImage }
        let rect = rectangle, annotations = marks
        let job = Task.detached(priority: .userInitiated) {
            let image = try frame.cropped(to: rect)
            let edits = frame.edits(for: rect, marks: annotations).recognitionEdits
            try Task.checkCancellation()
            let content = try EditedImageRenderer.render(image, edits: edits)
            try Task.checkCancellation()
            let geometry = RecognitionGeometry(source: CGSize(width: image.width, height: image.height), edits: edits)
            return try TextRecognition.recognize(content, geometry: geometry)
        }
        let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
        try Task.checkCancellation()
        return result
    }
}

@MainActor
func copySelectionText(_ text: String, to board: NSPasteboard) throws {
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SelectionIssue.emptyText }
    let item = NSPasteboardItem()
    guard item.setString(text, forType: .string) else { throw CaptureFailure.clipboard }
    board.clearContents()
    guard board.writeObjects([item]) else { throw CaptureFailure.clipboard }
}
