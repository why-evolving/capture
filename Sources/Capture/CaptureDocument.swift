import AppKit
import CaptureCore
import Combine
import UniformTypeIdentifiers

enum CopyVariant { case current, plain, original }

/// Snapshot at the start of an export/drag. No view size or comparison state participates.
struct ImageDelivery: Sendable {
    let image: CGImage
    let edits: ImageEdits
    let style: CaptureStyle?
    let scale: Double
    func rendered(opaque: Bool = false) throws -> CGImage {
        let content = try EditedImageRenderer.render(image, edits: edits)
        try Task.checkCancellation()
        return try StyleCompositor.render(content, style: style, scale: scale, opaque: opaque)
    }
}

@MainActor
final class CaptureDocument: ObservableObject, Identifiable {
    let id: UUID
    let original: CGImage
    let isSample: Bool
    @Published var selectedPresetID: String?
    func selectedPreset(in presets: [StylePreset]) -> StylePreset? {
        if let selectedPresetID, let preset = presets.first(where: { $0.id == selectedPresetID && $0.style == style }) {
            return preset
        }
        return presets.first { $0.style == style }
    }
    let createdAt: Date
    private let initialStyle: CaptureStyle
    private let initialUseStyle: Bool
    @Published private(set) var style: CaptureStyle
    @Published private(set) var useStyle: Bool
    @Published private(set) var edits = ImageEdits() {
        didSet {
            if edits.annotations.filter({ $0.kind.isMask }) != oldValue.annotations.filter({ $0.kind.isMask }) {
                maskRevision += 1
            }
        }
    }
    @Published var showOriginal = false
    @Published var selectedAnnotationID: UUID?
    @Published private(set) var preview: NSImage?
    @Published private(set) var contentPreview: NSImage?
    @Published private(set) var rendering = false
    @Published var message: String?
    @Published var savedMessage: String?
    @Published var saveError: String?
    @Published var showingRecognition = false
    @Published var outputFormat: ImageFormat = .png { didSet { onContentChange?() } }
    @Published var outputScale = 1.0 {
        didSet {
            guard outputScale != oldValue else { return }
            invalidateCopy()
            onContentChange?()
        }
    }
    @Published var jpegQuality = 0.9 { didSet { onContentChange?() } }
    @Published var filename = "Screenshot" { didSet { onContentChange?() } }
    @Published var copiedImage: NSImage?
    @Published var copyLabel = ""
    @Published var copiedDimensions = ""
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published var favorite = false { didSet { onContentChange?() } }
    var onContentChange: (() -> Void)?
    var onStyleChange: ((CaptureStyle) -> Void)?
    private var history: [(CaptureStyle, Bool, ImageEdits)]
    private var historyIndex = 0
    private var originalPNGCache: Data?
    private var renderTask: Task<Void, Never>?
    private var revision = 0
    private var previewRevision: Int?
    private(set) var outputRevision = 0
    private var maskRevision = 0
    private struct CopyReceipt {
        let revision: Int
        let masks: Int
        let board: NSPasteboard.Name
        let changeCount: Int
        let variant: CopyVariant
        let savedName: String?
    }
    @Published private var receipt: CopyReceipt?
    @Published var showsCopyNotice = false
    enum CopyState { case empty, current, plain, modified, replaced, original }
    func noteCopy(on board: NSPasteboard, variant: CopyVariant, savedName: String? = nil) {
        if variant != .current { copiedImage = nil }
        receipt = CopyReceipt(revision: outputRevision, masks: maskRevision, board: board.name,
                              changeCount: board.changeCount, variant: variant, savedName: savedName)
        savedMessage = nil
        message = nil
        showsCopyNotice = true
    }
    var masksChanged: Bool { receipt.map { $0.masks != maskRevision } ?? false }
    func copyState(on board: NSPasteboard) -> CopyState {
        guard let receipt else { return .empty }
        guard receipt.board == board.name, receipt.changeCount == board.changeCount else { return .replaced }
        guard receipt.revision == outputRevision else { return .modified }
        switch receipt.variant {
        case .original: return .original
        case .plain: return .plain
        case .current: return .current
        }
    }
    func copyNotice(for state: CopyState) -> String? {
        switch state {
        case .empty: return nil
        case .modified:
            if receipt?.variant == .original { return "剪贴板仍是原始截图，不含编辑和遮挡" }
            return masksChanged ? "遮挡已改，剪贴板仍是上一版" : "图片已修改，请重新复制"
        case .replaced: return "剪贴板已更新"
        case .current: return receipt?.savedName.map { "已复制并保存 " + $0 } ?? "当前图片已复制"
        case .plain: return "已复制 · 无美化 · " + copiedDimensions + " px"
        case .original: return "已复制原始截图，不含编辑和遮挡"
        }
    }
    private func invalidateCopy() {
        outputRevision += 1
        if savedMessage != nil { savedMessage = nil }
        if copiedImage != nil { copiedImage = nil }
        if receipt != nil && !showsCopyNotice { showsCopyNotice = true }
    }
    // Editors may keep drawing their last good frame while scrubbing. A share surface must not.
    var sharingPreview: NSImage? {
        if let receipt, receipt.revision == outputRevision, receipt.variant == .current, let copiedImage { return copiedImage }
        return previewRevision == revision ? preview : nil
    }
    private var approvedEdits: ImageEdits?
    var privacyReviewed: Bool {
        get { approvedEdits != nil }
        set {
            // Never downgrade an approved document to writing the raw original on the next autosave.
            if newValue { approvedEdits = edits }
        }
    }
    private var grouping = false
    private var groupRecorded = false

    init(image: CGImage, style: CaptureStyle, useStyle: Bool, isSample: Bool = false, id: UUID = UUID(), createdAt: Date = Date(), edits: ImageEdits = ImageEdits()) {
        self.id = id; self.createdAt = createdAt; self.edits = edits
        original = image; self.style = style; self.useStyle = useStyle; self.isSample = isSample
        initialStyle = style; initialUseStyle = useStyle
        history = [(style, useStyle, edits)]
        filename = "Capture-" + DateFormatter.captureName.string(from: createdAt)
        requestPreview()
    }
    var dimensions: CGSize {
        let size = edits.displayedSize(source: CGSize(width: original.width, height: original.height))
        if !useStyle { return size }
        return (try? RenderLayout.make(source: size, style: style).canvasSize) ?? .zero
    }
    var dimensionLabel: String { "\(Int(dimensions.width)) × \(Int(dimensions.height)) px" }
    var estimatedMemoryBytes: Int {
        original.bytesPerRow * original.height + (originalPNGCache?.count ?? 0) + [preview, contentPreview, copiedImage].compactMap { $0 }.reduce(0) { total, image in
            total + Int(image.size.width * image.size.height) * 4
        }
    }
    var exportLabel: String {
        "\(Int((dimensions.width * outputScale).rounded())) × \(Int((dimensions.height * outputScale).rounded())) px"
    }
    func setStyle(_ value: CaptureStyle) { change(style: value, enabled: true) }
    func enableBeauty() { if !useStyle { change(style: style, enabled: true) } }
    func change(style: CaptureStyle, enabled: Bool) {
        guard style.isValid, style != self.style || enabled != useStyle else { return }
        self.style = style; useStyle = enabled; showOriginal = false
        recordHistory(); onStyleChange?(style); requestPreview()
    }
    private func recordHistory() {
        if grouping && groupRecorded {
            history[historyIndex] = (style, useStyle, edits); updateHistoryState(); return
        }
        history = Array(history.prefix(historyIndex + 1)); history.append((style, useStyle, edits))
        if history.count > 80 { history.removeFirst() }
        historyIndex = history.count - 1
        updateHistoryState()
        if grouping { groupRecorded = true }
    }
    func groupChanges(_ active: Bool) { grouping = active; groupRecorded = false }
    @discardableResult
    func setEdits(_ value: ImageEdits) -> Bool {
        guard value.isValid else { message = "无法应用内容编辑：最多 500 个标注，文字最多 2000 字。"; return false }
        guard value != edits else { return false }
        edits = value; showOriginal = false; recordHistory(); requestPreview()
        if let selectedAnnotationID, !edits.annotations.contains(where: { $0.id == selectedAnnotationID }) { self.selectedAnnotationID = nil }
        return true
    }
    @discardableResult
    func addAnnotation(_ annotation: Annotation) -> Bool {
        var next = edits; next.annotations.append(annotation); return setEdits(next)
    }
    func deleteAnnotation(_ id: UUID) {
        var next = edits; next.annotations.removeAll { $0.id == id }; setEdits(next)
    }
    func rotate() { var next = edits; next.quarterTurns = (next.quarterTurns + 1) % 4; setEdits(next) }
    func flip() { var next = edits; next.flipHorizontal.toggle(); setEdits(next) }
    func removeEdits() { var clean = ImageEdits(); clean.captureScale = edits.captureScale; setEdits(clean) }
    func suggestBackground() {
        guard let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return }
        context.draw(original, in: CGRect(x: 0, y: 0, width: 40, height: 40))
        var red = 0.0, green = 0.0, blue = 0.0, weight = 0.0
        for pixel in 0..<1600 where bytes[pixel * 4 + 3] > 200 {
            let r = Double(bytes[pixel * 4]) / 255, g = Double(bytes[pixel * 4 + 1]) / 255, b = Double(bytes[pixel * 4 + 2]) / 255
            let saturation = max(r, g, b) - min(r, g, b)
            guard saturation > 0.05 else { continue }
            red += r * saturation; green += g * saturation; blue += b * saturation; weight += saturation
        }
        let sampled = weight > 0 ? NSColor(srgbRed: red / weight, green: green / weight, blue: blue / weight, alpha: 1) : NSColor(CaptureTheme.accent)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        sampled.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        let a = NSColor(calibratedHue: hue, saturation: min(0.5, saturation * 0.45 + 0.12), brightness: 0.9, alpha: 1).usingColorSpace(.sRGB)!
        let b = NSColor(calibratedHue: (hue + 0.07).truncatingRemainder(dividingBy: 1), saturation: min(0.25, saturation * 0.2 + 0.06), brightness: 0.99, alpha: 1).usingColorSpace(.sRGB)!
        var next = style; next.background = .gradient
        next.firstColor = CaptureCore.RGBColor(red: a.redComponent, green: a.greenComponent, blue: a.blueComponent)
        next.secondColor = CaptureCore.RGBColor(red: b.redComponent, green: b.greenComponent, blue: b.blueComponent)
        setStyle(next)
    }
    func undo() {
        guard historyIndex > 0 else { return }
        historyIndex -= 1; restoreHistory()
    }
    func redo() {
        guard historyIndex + 1 < history.count else { return }
        historyIndex += 1; restoreHistory()
    }
    private func restoreHistory() {
        grouping = false; groupRecorded = false; showOriginal = false
        (style, useStyle, edits) = history[historyIndex]
        if let selectedAnnotationID, !edits.annotations.contains(where: { $0.id == selectedAnnotationID }) { self.selectedAnnotationID = nil }
        updateHistoryState(); onStyleChange?(style); requestPreview()
    }
    private func updateHistoryState() { canUndo = historyIndex > 0; canRedo = historyIndex + 1 < history.count }
    func reset() { change(style: initialStyle, enabled: initialUseStyle) }
    func requestPreview() {
        revision += 1
        invalidateCopy()
        onContentChange?()
        let token = revision
        renderTask?.cancel()
        let source = original, style = useStyle ? style : nil, edits = edits
        rendering = true
        renderTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 35_000_000)
                guard !Task.isCancelled else { return }
                let worker = Task.detached(priority: .userInitiated) {
                    let content = try EditedImageRenderer.render(source, edits: edits)
                    try Task.checkCancellation()
                    // Keep enough pixels for the editor on a Retina display.
                    // Copy/export always render independently from the original.
                    return (try StyleCompositor.render(content, style: style, previewLimit: 2800),
                            try StyleCompositor.render(content, style: nil, previewLimit: 2800))
                }
                let pair = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, let self, self.revision == token else { return }
                self.previewRevision = token
                self.preview = NSImage(cgImage: pair.0, size: NSSize(width: pair.0.width, height: pair.0.height))
                self.contentPreview = NSImage(cgImage: pair.1, size: NSSize(width: pair.1.width, height: pair.1.height))
                self.rendering = false
            } catch {
                guard let self, self.revision == token, !Task.isCancelled else { return }
                self.message = error.localizedDescription; self.rendering = false
            }
        }
    }
    func delivery(originalOnly: Bool = false, scale: Double? = nil, contentOnly: Bool = false) -> ImageDelivery {
        delivery(for: originalOnly ? .original : contentOnly ? .plain : .current, scale: contentOnly ? 1 : scale)
    }
    func delivery(for variant: CopyVariant, scale: Double? = nil) -> ImageDelivery {
        ImageDelivery(image: original, edits: variant == .original ? ImageEdits() : edits,
                      style: variant == .current && useStyle ? style : nil,
                      scale: variant == .original ? 1 : (scale ?? outputScale))
    }
    func rendered(originalOnly: Bool = false, scale: Double? = nil, opaque: Bool = false, contentOnly: Bool = false) async throws -> CGImage {
        let snapshot = delivery(originalOnly: originalOnly, scale: scale, contentOnly: contentOnly)
        let worker = Task.detached(priority: .userInitiated) { try snapshot.rendered(opaque: opaque) }
        return try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }
    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        var names = Set<String>()
        provider.suggestedName = LibraryDragItem.pngName(filename, used: &names)
        let snapshot = delivery()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            let progress = Progress(totalUnitCount: 1)
            let task = Task.detached(priority: .userInitiated) {
                defer { progress.completedUnitCount = 1 }
                do {
                    let result = try snapshot.rendered()
                    try Task.checkCancellation()
                    completion(try StyleCompositor.encode(result), nil)
                } catch { completion(nil, error) }
            }
            progress.cancellationHandler = { task.cancel() }
            return progress
        }
        return provider
    }
    /// Automatic history has a separate trust boundary. A later Undo must not export an
    /// unreviewed original. Preserve only the approved pixels under the editable style.
    func historySnapshot() async throws -> CaptureProject {
        guard let approvedEdits else { return try await projectSnapshot() }
        let image = original
        var flattened = ImageEdits()
        flattened.captureScale = approvedEdits.captureScale
        let reviewedName = String(("已核对 · " + filename).prefix(200))
        var project = CaptureProject(id: id, createdAt: createdAt, name: reviewedName, favorite: favorite,
                                     originalPNG: Data(), style: style, useStyle: useStyle,
                                     edits: flattened, format: outputFormat, scale: outputScale, quality: jpegQuality)
        let worker = Task.detached(priority: .utility) {
            let content = try EditedImageRenderer.render(image, edits: approvedEdits)
            try Task.checkCancellation()
            return try StyleCompositor.encode(content)
        }
        project.originalPNG = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        try Task.checkCancellation()
        return project
    }
    func projectSnapshot() async throws -> CaptureProject {
        let source = original
        var value = CaptureProject(id: id, createdAt: createdAt, name: filename, favorite: favorite, originalPNG: Data(), style: style, useStyle: useStyle, edits: edits, format: outputFormat, scale: outputScale, quality: jpegQuality)
        if let cached = originalPNGCache { value.originalPNG = cached }
        else {
            let worker = Task.detached(priority: .utility) { try StyleCompositor.encode(source) }
            let data = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            originalPNGCache = data; value.originalPNG = data
        }
        try Task.checkCancellation()
        return value
    }
    static func restore(_ project: CaptureProject, image: CGImage) -> CaptureDocument {
        let document = CaptureDocument(image: image, style: project.style, useStyle: project.useStyle, id: project.id, createdAt: project.createdAt, edits: project.edits)
        document.originalPNGCache = project.originalPNG
        document.filename = project.name; document.favorite = project.favorite
        document.outputFormat = project.format; document.outputScale = project.scale; document.jpegQuality = project.quality
        return document
    }
    func originalImage() -> NSImage { NSImage(cgImage: original, size: NSSize(width: original.width, height: original.height)) }
}

extension DateFormatter {
    static let captureName: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()
}
