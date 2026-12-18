import AppKit
import SwiftUI
import CaptureCore

/// A capture isn't delivered, remembered or sent to the thumbnail until this review resolves.
@MainActor
final class PrivacyReview: NSObject, ObservableObject, NSWindowDelegate {
    enum Stage { case scanning, choosing, confirmOmissions, failed }
    typealias Scanner = @Sendable (CGImage) throws -> [RecognizedLine]
    @Published private(set) var stage: Stage = .scanning
    @Published private var actualPreview: NSImage?
    @Published var strengthen = false
    private var solidPreview: NSImage?
    var preview: NSImage? { strengthen ? solidPreview : actualPreview }
    var hasSoftMasks: Bool { solidPreview != nil }
    @Published private(set) var lines = [RecognizedLine]()
    @Published private(set) var marked = Set<UUID>()
    @Published private(set) var manual = [UnitRect]()
    @Published var drawing = false
    @Published var dragging = false
    var canDraw: Bool { stage == .choosing && edits.annotations.count + lines.count + manual.count < 500 }
    @Published var focused: UUID?
    @Published private(set) var warning = ""
    private(set) var window: NSWindow?
    private var task: Task<Void,Never>?
    private var result: CheckedContinuation<ImageEdits,Error>?
    private var attempt = 0
    private var session = UUID()
    private var edits = ImageEdits()
    private var source: CGImage?
    var scanner: Scanner = { try TextRecognition.recognize($0).privacyCandidates }

    func run(_ document: CaptureDocument, on screen: NSScreen?) async throws -> ImageEdits {
        guard result == nil else { throw CancellationError() }
        try Task.checkCancellation()
        let ticket = UUID()
        session = ticket
        source = document.original; edits = document.edits
        let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:736,height:422),
            styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false, screen: screen)
        panel.isReleasedWhenClosed = false; panel.title = "Capture · 检查后复制"
        panel.hidesOnDeactivate = false; panel.level = .floating; panel.delegate = self
        // The scanning placeholder must not set the later review window's min size.
        let host = NSHostingView(rootView: PrivacyReviewView(model: self))
        host.sizingOptions = []
        let container = NSView(frame: CGRect(x:0,y:0,width:780,height:462))
        host.frame = container.bounds
        host.autoresizingMask = [.width,.height]
        container.addSubview(host)
        panel.contentView = container
        panel.contentMinSize = NSSize(width: 680, height: 400)
        panel.setContentSize(NSSize(width: 780, height: 462))
        panel.center(); self.window = panel
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.result = continuation
                panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true)
                scan()
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.session == ticket else { return }
                self.cancel()
            }
        }
    }

    func scan() {
        guard let source, result != nil else { return }
        task?.cancel(); attempt += 1
        let token = attempt, edits = edits, scan = scanner
        manual = []; drawing = false; dragging = false
        stage = .scanning; marked = []; lines = []; focused = nil; actualPreview = nil; solidPreview = nil; strengthen = false; warning = ""
        task = Task { [weak self] in
            do {
                let worker = Task.detached(priority: .userInitiated) {
                    let image = try EditedImageRenderer.render(source, edits: edits.recognitionEdits)
                    try Task.checkCancellation()
                    let candidates = try scan(image)
                    try Task.checkCancellation()
                    guard candidates.allSatisfy({ $0.bounds.isValid }), candidates.count <= 500 - edits.annotations.count else {
                        throw CaptureFailure.persistence("候选超限或位置无效，请缩小范围后重试。")
                    }
                    // The scanner never sees soft masks. Review must show the actual output,
                    // not imply irreversible redaction when the user chose an aesthetic blur.
                    let actual = edits == edits.recognitionEdits ? image : try EditedImageRenderer.render(source, edits: edits)
                    return (actual, image, candidates)
                }
                let (actual,image,candidates) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                               onCancel: { worker.cancel() })
                guard let self, !Task.isCancelled, token == self.attempt, self.result != nil else { return }
                let size = NSSize(width: image.width,height:image.height)
                self.actualPreview = NSImage(cgImage:actual,size:size)
                self.solidPreview = edits == edits.recognitionEdits ? nil : NSImage(cgImage:image,size:size)
                self.lines = candidates; self.marked = Set(candidates.map(\.id))
                self.focused = candidates.first?.id
                self.stage = .choosing
            } catch {
                guard let self, !Task.isCancelled, token == self.attempt else { return }
                self.warning = "本机识别未完成。请重试，或返回后缩小选区。"
                self.stage = .failed
            }
        }
    }
    func toggle(_ item: RecognizedLine) {
        guard stage == .choosing else { return }
        focused = item.id
        if !marked.insert(item.id).inserted { marked.remove(item.id) }
    }
    @discardableResult
    func addMask(_ region: UnitRect) -> Bool {
        guard canDraw, region.isValid else { return false }
        manual.append(region)
        if !canDraw { drawing = false }
        return true
    }
    func undoMask() {
        guard stage == .choosing, !dragging, !manual.isEmpty else { return }
        manual.removeLast()
    }
    func revise() { if stage == .confirmOmissions { stage = .choosing } }
    func accept() {
        guard let source, !dragging, stage == .choosing || stage == .confirmOmissions else { return }
        drawing = false
        if stage == .choosing && marked.count != lines.count { stage = .confirmOmissions; return }
        var output = strengthen && hasSoftMasks ? edits.recognitionEdits : edits
        let geometry = RecognitionGeometry(source: CGSize(width: source.width, height: source.height), edits: edits)
        for line in lines where marked.contains(line.id) {
            output.annotations.append(geometry.redaction(line.protectionBounds))
        }
        output.annotations += manual.map(geometry.redaction)
        guard output.isValid else { warning = "部分遮挡无法应用，请返回并调整范围。"; stage = .failed; return }
        finish(.success(output))
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { cancel(); return false }
    func cancel() { finish(.failure(CancellationError())) }
    private func finish(_ outcome: Result<ImageEdits,Error>) {
        guard let result else { return }
        self.result = nil
        attempt += 1; task?.cancel(); task = nil
        window?.delegate = nil; window?.orderOut(nil); window?.close(); window = nil
        manual = []; dragging = false; drawing = false
        source = nil; actualPreview = nil; solidPreview = nil; focused = nil; lines = []; marked = []; edits = ImageEdits()
        result.resume(with: outcome)
    }
}

private struct PrivacyReviewView: View {
    @ObservedObject var model: PrivacyReview

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:10) {
                Image(systemName:"checkmark.shield.fill").font(.system(size:19)).foregroundStyle(CaptureTheme.accent)
                Text("检查后复制").font(.system(size:18,weight:.semibold))
                Spacer()
                if model.stage == .choosing {
                    if !model.manual.isEmpty {
                        Button { model.undoMask() } label: {
                            StudioLabel("撤销补画", systemImage: "arrow.uturn.backward")
                        }.keyboardShortcut("z", modifiers: .command).disabled(model.dragging)
                    }
                    Button { model.drawing.toggle() } label: {
                        StudioLabel(model.drawing ? "完成补画" : "补画遮挡", systemImage: model.drawing ? "checkmark" : "pencil.and.outline")
                    }.disabled(!model.canDraw || model.dragging)
                        .help("在图片上拖出实心矩形，⌘Z 撤销最后一处")
                } else {
                    Text("仅在本机识别").font(.system(size:12)).foregroundStyle(.secondary)
                }
            }
            if model.stage == .scanning || model.stage == .failed {
                VStack(spacing:14) {
                    if model.stage == .scanning {
                        ProgressView()
                        Text("正在本机查找文字和二维码…")
                    } else {
                        Image(systemName:"exclamationmark.triangle").font(.title).foregroundStyle(.orange)
                        Text(model.warning)
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                HStack(alignment:.top,spacing:16) {
                    if let preview = model.preview {
                        ReviewCanvas(model: model, preview: preview)
                    }
                    VStack(alignment:.leading,spacing:10) {
                        let summary = model.lines.isEmpty ? "未找到常见敏感信息" : "遮挡 \(model.marked.count) / \(model.lines.count) 项"
                        Text(summary + (model.manual.isEmpty ? "" : " · 补画 \(model.manual.count) 处"))
                            .font(.system(size:13,weight:.semibold))
                        if model.hasSoftMasks {
                            Toggle("将模糊和像素化改为实心遮挡", isOn:$model.strengthen)
                                .toggleStyle(.checkbox).font(.system(size:12))
                            if !model.strengthen {
                                Text("这些区域未参与识别，可能仍可辨认。")
                                    .font(.system(size:11)).foregroundStyle(.secondary)
                            }
                        }
                        if model.stage == .confirmOmissions {
                            Text("有 \(model.lines.count-model.marked.count) 项将保持可见，仍要复制吗？").foregroundStyle(.orange)
                            Button("返回检查") { model.revise() }
                        } else if !model.lines.isEmpty {
                            ScrollViewReader { proxy in
                                ScrollView {
                                    LazyVStack(alignment:.leading,spacing:4) {
                                        ForEach(model.lines) { line in
                                            Toggle(isOn: Binding(get: { model.marked.contains(line.id) }, set: { _ in model.toggle(line) })) {
                                                Text(verbatim: line.text).lineLimit(1).truncationMode(.middle)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }.toggleStyle(.checkbox).padding(7).id(line.id)
                                                .background(model.focused == line.id ? CaptureTheme.accent.opacity(0.10) : .clear,
                                                            in: RoundedRectangle(cornerRadius: 7))
                                                .onHover { if $0 { model.focused = line.id } }
                                        }
                                    }
                                }
                                .onChange(of: model.focused) { _, id in if let id { proxy.scrollTo(id) } }
                            }
                        }
                        Spacer(minLength:0)
                        Text("本机检查邮箱、电话、IP、卡号、密钥和二维码。可能有遗漏，请核对图片。")
                            .font(.system(size:12)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }.frame(width:242,alignment:.topLeading)
                }
            }
            Divider()
            HStack(spacing:12) {
                Text(model.drawing ? "拖动补画实心遮挡 · ⌘Z 撤销" : "确认前不会写入剪贴板或历史。")
                    .foregroundStyle(model.drawing ? CaptureTheme.accentText : .secondary).font(.system(size:12))
                Spacer()
                Button("取消") { model.cancel() }.keyboardShortcut(.cancelAction)
                if model.stage == .failed { Button("重试") { model.scan() }.keyboardShortcut(.defaultAction) }
                if model.stage == .choosing || model.stage == .confirmOmissions {
                    Button(model.stage == .confirmOmissions ? "仍然复制" : (model.marked.isEmpty && model.manual.isEmpty ? "复制" : "遮挡并复制")) {
                        model.accept()
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.dragging)
                }
            }.controlSize(.large).fixedSize(horizontal:false,vertical:true)
        }.padding(20).frame(minWidth:680,minHeight:400).background(CaptureTheme.chrome).tint(CaptureTheme.accent)
    }
}

/// Put the gesture on the fitted image, not the surrounding letterbox.
private struct ReviewCanvas: View {
    @ObservedObject var model: PrivacyReview
    let preview: NSImage
    @GestureState private var draft: UnitRect?

    var body: some View {
        Image(nsImage: preview).resizable().scaledToFit()
            .overlay {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        ForEach(model.lines) { item in
                            let chosen = model.marked.contains(item.id)
                            let rect = item.protectionBounds.pixels(in: proxy.size)
                            Rectangle()
                                .fill(chosen ? Color(white: 0.06) : Color.orange.opacity(0.18))
                                .overlay(Rectangle().stroke(model.focused == item.id ? CaptureTheme.accent :
                                    (chosen ? .clear : .orange), lineWidth: model.focused == item.id ? 2 : 1))
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .onTapGesture { if model.stage == .choosing { model.focused = item.id } }
                        }
                        ForEach(model.manual.indices, id: \.self) { index in
                            let rect = model.manual[index].pixels(in: proxy.size)
                            Rectangle().fill(Color(white: 0.06))
                                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        }
                        if let draft {
                            let rect = draft.pixels(in: proxy.size)
                            Rectangle().fill(Color(white: 0.06)).overlay(Rectangle().stroke(CaptureTheme.accent, lineWidth: 2))
                                .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                        }
                        if model.drawing {
                            Color.clear.contentShape(Rectangle()).gesture(paint(in: proxy.size))
                        }
                    }
                }
            }
            .onChange(of: draft) { _, value in model.dragging = value != nil }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(CaptureTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityLabel("选区与待遮挡位置")
    }

    private func paint(in size: CGSize) -> some Gesture {
        func region(_ value: DragGesture.Value) -> UnitRect {
            func unit(_ p: CGPoint) -> CaptureCore.UnitPoint {
                CaptureCore.UnitPoint(p.x / size.width, p.y / size.height).clamped
            }
            return UnitRect(unit(value.startLocation), unit(value.location))
        }
        return DragGesture(minimumDistance: 2)
            .updating($draft) { value, state, _ in state = region(value) }
            .onEnded { value in
                let rect = region(value)
                if min(rect.width * size.width, rect.height * size.height) >= 2 { model.addMask(rect) }
            }
    }
}
