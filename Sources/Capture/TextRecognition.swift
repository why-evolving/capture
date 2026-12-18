import AppKit
import SwiftUI
import Vision
import CaptureCore

struct RecognizedLine: Identifiable, Sendable {
    let id = UUID()
    let text: String
    let bounds: UnitRect
    enum Kind: Sendable { case line, code(Int, protected: Bool) }
    var kind: Kind = .line
    var isCode: Bool { if case .code = kind { return true }; return false }
    var hidden: Bool { if case .code(_, let protected) = kind { return protected }; return false }
    var codeName: String { if case .code(let number, _) = kind { return "二维码 \(number)" }; return "" }
    var displayText: String {
        if hidden { return "已有遮挡，请检查是否盖全" }
        return text.isEmpty ? "未能解码，可实心遮挡" : text
    }
    var protectionBounds: UnitRect { bounds.paddedForRedaction(code: isCode) }
    var isSensitive: Bool {
        let patterns = [#"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#, #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#,
                        #"\b(?:sk-|ghp_|github_pat_|AKIA)[A-Za-z0-9_-]{12,}"#, #"(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)"#,
                        #"(?<!\d)(?:\d[ -]?){15,19}(?!\d)"#]
        return patterns.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

struct RecognizedContent: Sendable {
    var lines: [RecognizedLine]
    var symbols: [RecognizedLine]
    var regions: [RecognizedLine] { lines + symbols }
    var codes: [String] { symbols.compactMap { $0.hidden || $0.text.isEmpty ? nil : $0.text } }
    var privacyCandidates: [RecognizedLine] {
        // A privacy check has no use for a barcode payload. Never hand one to its UI.
        lines.filter(\.isSensitive) + symbols.map { RecognizedLine(text: $0.codeName, bounds: $0.bounds, kind: $0.kind) }
    }
    var text: String { lines.map(\.text).joined(separator: "\n") }
}

enum TextRecognition {
    static func recognize(_ image: CGImage, geometry: RecognitionGeometry? = nil) throws -> RecognizedContent {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        let supported = try request.supportedRecognitionLanguages()
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"].filter { supported.contains($0) }
        let codes = VNDetectBarcodesRequest(); codes.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request, codes])
        try Task.checkCancellation()
        guard (codes.results?.count ?? 0) <= 500, (request.results?.count ?? 0) <= 5000 else {
            throw SelectionIssue.tooManyResults
        }
        func bounds(_ box: CGRect) throws -> UnitRect {
            let region = UnitRect(UnitPoint(box.minX, 1 - box.maxY).clamped, UnitPoint(box.maxX, 1 - box.minY).clamped)
            guard region.isValid else { throw CaptureFailure.invalidImage }
            return region
        }
        let sorted = (codes.results ?? []).sorted {
            let a = $0.boundingBox, b = $1.boundingBox
            return a.maxY == b.maxY ? a.minX < b.minX : a.maxY > b.maxY
        }
        let symbols = try sorted.enumerated().map { index, code in
            let region = try bounds(code.boundingBox)
            let protected = geometry?.touchesMask(region) == true
            let payload = protected ? "" : (code.payloadStringValue ?? "")
            return RecognizedLine(text: payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : payload,
                                  bounds: region, kind: .code(index + 1, protected: protected))
        }
        let lines = try (request.results ?? []).compactMap { observation -> RecognizedLine? in
            guard let text = observation.topCandidates(1).first?.string, !text.isEmpty else { return nil }
            let region = try bounds(observation.boundingBox)
            // A QR finder pattern isn't a line of text, even when OCR thinks it saw characters.
            guard !symbols.contains(where: { $0.bounds.contains(region.center) }),
                  geometry?.touchesMask(region) != true else { return nil }
            return RecognizedLine(text: text, bounds: region)
        }
        return RecognizedContent(lines: lines, symbols: symbols)
    }
}

private typealias RecognitionState<Value> = SwiftUI.State<Value>

struct RecognitionView: View {
    @ObservedObject var document: CaptureDocument
    var pasteboard: NSPasteboard = .general
    @Environment(\.dismiss) private var dismiss
    @RecognitionState private var result: RecognizedContent?
    @RecognitionState private var text = ""
    @RecognitionState private var processing = true
    @RecognitionState private var message = ""
    @RecognitionState private var joinLines = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Text("提取文字与二维码").font(.system(size: 20, weight: .semibold))
                Spacer()
                StudioLabel("本机识别", systemImage: "lock.shield").foregroundStyle(.secondary)
            }
            if processing {
                VStack(spacing: 8) {
                    ProgressView("正在识别文字和二维码…")
                    Text("首次载入可能需要一些时间。").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TextEditor(text: $text).font(.system(size: 14)).padding(10)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CaptureTheme.border))
                    .accessibilityLabel("识别文字，可编辑")
                if let result {
                    if !result.symbols.isEmpty {
                        RecognitionCodes(values: result.symbols, copy: copy, redact: { redact([$0]) })
                    }
                    let count = result.lines.filter(\.isSensitive).count
                    if count > 0 {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("发现 \(count) 行可能包含敏感信息").fontWeight(.medium)
                                Text("按整行实色遮挡，可撤销。分享前请检查。").foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("遮挡这些行") { redact(result.lines.filter(\.isSensitive)) }
                        }.padding(12).background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            HStack(spacing: 8) {
                Toggle("合并换行", isOn: $joinLines).toggleStyle(.checkbox).disabled(processing)
                Spacer()
                Text(message).foregroundStyle(.secondary).lineLimit(2).help(message)
                Button(processing ? "取消" : "完成") { dismiss() }.keyboardShortcut(.cancelAction)
                Button {
                    copy(joinLines ? text.replacingOccurrences(of: "\n", with: " ") : text)
                } label: { StudioLabel("复制文字", systemImage: "doc.on.doc") }
                    .buttonStyle(CaptureActionStyle(primary: true)).disabled(processing || text.isEmpty)
                    .keyboardShortcut(.defaultAction)
            }
        }.font(.system(size: 12)).padding(24).frame(width: 640, height: 540)
            .background(CaptureTheme.chrome).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
            .task(id: document.edits) { await recognize() }
    }
    private func recognize() async {
        processing = true; result = nil; text = ""; message = ""
        let edits = document.edits
        do {
            let original = document.original
            let worker = Task.detached(priority: .userInitiated) {
                let image = try EditedImageRenderer.render(original, edits: edits.recognitionEdits)
                try Task.checkCancellation()
                let geometry = RecognitionGeometry(source: CGSize(width: original.width, height: original.height), edits: edits)
                return try TextRecognition.recognize(image, geometry: geometry)
            }
            let value = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            guard !Task.isCancelled, document.edits == edits else { return }
            result = value; text = value.text
            if value.text.isEmpty { message = value.symbols.isEmpty ? "未识别到文字，请尝试更清晰的截图。" : "已识别二维码。" }
            processing = false
        } catch {
            guard !Task.isCancelled else { return }
            processing = false; message = error.localizedDescription
        }
    }
    private func copy(_ value: String) {
        do { try copySelectionText(value, to: pasteboard); message = "已复制" }
        catch { message = "复制失败，请重试。" }
    }
    private func redact(_ regions: [RecognizedLine]) {
        var edits = document.edits
        let size = CGSize(width: document.original.width, height: document.original.height)
        let geometry = RecognitionGeometry(source: size, edits: edits)
        edits.annotations += regions.map { geometry.redaction($0.protectionBounds) }
        guard edits.isValid else { message = "最多保留 500 条标记"; return }
        guard document.setEdits(edits) else { message = document.message ?? "没有可遮挡的内容。"; return }
        dismiss()
    }
}

/// Keep the editor and footer reachable even for a page full of barcodes.
struct RecognitionCodes: View {
    let values: [RecognizedLine]
    let copy: (String) -> Void
    let redact: (RecognizedLine) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                ForEach(values) { item in
                    HStack(spacing: 10) {
                        StudioLabel(item.codeName, systemImage: "qrcode")
                            .frame(width: 88, alignment: .leading)
                        Text(verbatim: item.displayText).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            .help(item.displayText)
                        Button("实心遮挡") { redact(item) }.accessibilityLabel("遮挡\(item.codeName)")
                        Button("复制") { copy(item.text) }.disabled(item.text.isEmpty || item.hidden)
                            .accessibilityLabel("复制\(item.codeName)")
                    }
                }
            }
        }.frame(height: values.count > 1 ? 72 : 32)
    }
}
