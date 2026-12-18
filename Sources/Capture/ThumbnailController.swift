import AppKit
import SwiftUI
import CaptureCore

@MainActor
final class ThumbnailController {
    private(set) var panel: NSPanel?
    private var timer: Timer?
    private var deadline: Date?
    private var remaining: TimeInterval = 6
    private var manualDismissal = false
    private var hover = false
    private var holdCount = 0
    private(set) var navigation: ThumbnailNavigation?
    private var observers: [NSObjectProtocol] = []
    private var trackingMenus: Set<ObjectIdentifier> = []
    var frame: CGRect? { panel?.frame }
    var isVisible: Bool { panel?.isVisible == true }
    var hasScheduledDismissal: Bool { timer?.isValid == true }
    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, self.panel != nil, let menu = notification.object as? NSMenu,
                      self.trackingMenus.insert(ObjectIdentifier(menu)).inserted else { return }
                self.pause()
            }
        })
        observers.append(center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self, let menu = notification.object as? NSMenu,
                      self.trackingMenus.remove(ObjectIdentifier(menu)) != nil else { return }
                self.resume()
            }
        })
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }
    func show(document: CaptureDocument, screen: NSScreen?, app: AppController) {
        dismiss()
        let navigation = ThumbnailNavigation()
        self.navigation = navigation
        let panel = ThumbnailPanel(contentRect: CGRect(x: 0, y: 0, width: 326, height: 260),
                                  styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false
        panel.level = .floating; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = ThumbnailView(document: document, app: app, onHover: { [weak self] value in self?.setHover(value) },
                                 onClose: { [weak self] in self?.dismiss() }, navigation: navigation)
        panel.move = { [weak app] step in
            guard let app else { return }
            navigation.move(step, in: app.recentDocuments, initial: document)
        }
        panel.dismiss = { [weak self] in self?.dismiss() }
        let hosting = NSHostingView(rootView: view)
        panel.contentView = hosting
        let size = hosting.fittingSize
        let bounds = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let options = app.store.preferences.presentation ?? PresentationOptions()
        let panelSize = CGSize(width: 326, height: max(220, size.height))
        panel.setFrame(CGRect(origin: options.corner.origin(in: bounds, size: panelSize), size: panelSize), display: true)
        self.panel = panel
        panel.orderFrontRegardless()
        manualDismissal = options.thumbnailSeconds == 0; remaining = Double(options.thumbnailSeconds); hover = false; holdCount = 0; schedule()
    }
    func dismiss() {
        timer?.invalidate(); timer = nil; deadline = nil
        panel?.orderOut(nil); panel?.close(); panel = nil; navigation = nil
        trackingMenus.removeAll(); holdCount = 0
    }
    func pause() { holdCount += 1; pauseTimer() }
    func resume() { holdCount = max(0, holdCount - 1); if holdCount == 0 && !hover { schedule() } }
    private func setHover(_ value: Bool) {
        guard hover != value else { return }
        hover = value
        if value { pauseTimer() } else if holdCount == 0 { schedule() }
    }
    private func pauseTimer() {
        if timer != nil, let deadline { remaining = max(0.25, deadline.timeIntervalSinceNow) }
        timer?.invalidate(); timer = nil
    }
    private func schedule() {
        guard panel != nil, !manualDismissal else { return }
        timer?.invalidate()
        deadline = Date().addingTimeInterval(remaining)
        timer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }
}

/// Never activate at capture time. After the user interacts with the panel, arrow keys
/// page through session documents without moving the global "last capture" pointer.
private final class ThumbnailPanel: NSPanel {
    var move: ((Int) -> Void)?
    var dismiss: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty {
            switch event.keyCode {
            case 123: move?(-1); return
            case 124: move?(1); return
            case 53: dismiss?(); return
            default: break
            }
        }
        super.sendEvent(event)
    }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ThumbnailNavigation: ObservableObject {
    @Published private var selected: UUID?
    func index(in documents: [CaptureDocument], initial: CaptureDocument) -> Int? {
        documents.firstIndex { $0.id == (selected ?? initial.id) } ?? documents.firstIndex { $0.id == initial.id }
    }
    func move(_ step: Int, in documents: [CaptureDocument], initial: CaptureDocument) {
        guard let i = index(in: documents, initial: initial), documents.indices.contains(i + step) else { return }
        selected = documents[i + step].id
    }
}

struct ThumbnailView: View {
    let document: CaptureDocument
    @ObservedObject var app: AppController
    var onHover: (Bool) -> Void
    var onClose: () -> Void
    @ObservedObject var navigation = ThumbnailNavigation()
    var body: some View {
        let documents = app.recentDocuments
        let index = navigation.index(in: documents, initial: document)
        ThumbnailBody(document: index.map { documents[$0] } ?? document, app: app, onHover: onHover,
                      onClose: onClose, index: index, move: { navigation.move($0, in: documents, initial: document) })
    }
}

private struct ThumbnailBody: View {
    @ObservedObject var document: CaptureDocument
    @ObservedObject var app: AppController
    var onHover: (Bool) -> Void
    var onClose: () -> Void
    let index: Int?
    let move: (Int) -> Void
    var body: some View {
        VStack(spacing: 6) {
            Button { app.showEditor(document) } label: {
                ZStack {
                    CaptureTheme.canvas
                    if let image = document.sharingPreview {
                        Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    } else if document.rendering {
                        ProgressView().controlSize(.small)
                    } else {
                        StudioLabel("预览不可用，点按编辑", systemImage: "exclamationmark.triangle")
                    }
                }.frame(height: 172).clipShape(RoundedRectangle(cornerRadius: 11))
            }.buttonStyle(.plain).accessibilityLabel("编辑当前图片")
                .help("点按编辑，拖出当前成品").onDrag { document.itemProvider() }
            HStack(spacing: 4) {
                TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                    let state = document.copyState(on: app.clipboard)
                    HStack(spacing: 4) {
                        copyStatus(state)
                        Spacer(minLength: 4)
                        if index == nil || app.recentDocuments.count <= 1 {
                            let copied = state == .original || state == .plain || state == .current
                            Text(copied ? document.copiedDimensions + " px" : document.exportLabel)
                                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                    }
                }
                if let index, app.recentDocuments.count > 1 {
                    pageButton(-1, disabled: index == 0)
                    Text("\(index+1) / \(app.recentDocuments.count)").monospacedDigit()
                        .foregroundStyle(.secondary).fixedSize()
                    pageButton(1, disabled: index+1 >= app.recentDocuments.count)
                }
            }.font(.system(size: 12)).frame(height: 28).padding(.leading, 4)
            HStack(spacing: 4) {
                Button { app.showEditor(document) } label: { StudioLabel("编辑", systemImage: "pencil").frame(maxWidth: .infinity) }
                    .buttonStyle(CaptureActionStyle(primary: true))
                Button { app.save(document) } label: { StudioLabel("保存", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                Button { app.pin(document) } label: { Image(systemName: "pin").frame(width: 12, height: 14) }.help("置顶参考").accessibilityLabel("置顶参考图").disabled(app.pinning)
                Button { app.recognize(document) } label: { Image(systemName: "text.viewfinder").frame(width: 12, height: 14) }.help("提取文字").accessibilityLabel("提取文字")
                Menu {
                    Button("复制当前截图") { Task { await app.copy(document, originalOnly: false) } }
                    AdditionalCopyActions(document: document, app: app)
                    Divider()
                    Button("复制原始截图（不含编辑）") { Task { await app.copy(document, originalOnly: true) } }
                    Button("保存原始截图（不含编辑）…") { app.save(document, originalOnly: true) }
                } label: {
                    // A native borderless menu reserves trailing space even with no indicator.
                    Color.clear.frame(width: StudioMetrics.height, height: StudioMetrics.height)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .frame(width: StudioMetrics.height, height: StudioMetrics.height)
                    .background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: StudioMetrics.radius))
                    .overlay {
                        Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.85)).allowsHitTesting(false)
                    }
                    .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radius).strokeBorder(CaptureTheme.border).allowsHitTesting(false))
                    .help("更多复制与保存选项").accessibilityLabel("更多截图操作")
                Button(action: onClose) { Image(systemName: "xmark").frame(width: 12, height: 14) }.help("收起，可从最近截图找回").accessibilityLabel("收起截图缩略图")
            }.buttonStyle(CaptureActionStyle()).font(.system(size: 12))
        }.padding(10).frame(width: 326).background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 17))
            .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(CaptureTheme.border))
            .onHover(perform: onHover)
    }

    private func pageButton(_ step: Int, disabled: Bool) -> some View {
        Button { move(step) } label: {
            Image(systemName: step < 0 ? "chevron.left" : "chevron.right")
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(disabled)
            .accessibilityLabel(step < 0 ? "上一张" : "下一张")
            .help(step < 0 ? "上一张（←）" : "下一张（→）")
    }

    @ViewBuilder private func copyStatus(_ state: CaptureDocument.CopyState) -> some View {
        if state == .current {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityHidden(true)
            Text(document.copyLabel).lineLimit(1).help(document.copyLabel+" · "+document.copiedDimensions).accessibilityLabel(document.copyLabel+" · "+document.copiedDimensions+" px")
        } else {
            let message = switch state {
            case .empty: "当前图片"
            case .modified: document.masksChanged ? "遮挡已改" : "已修改"
            case .plain: "已复制 · 无美化"
            case .replaced: "剪贴板已更新"
            case .original: "已复制原图"
            case .current: ""
            }
            let detail = (state == .plain || state == .original) ? message + " · " + document.copiedDimensions + " px" : message
            Text(message).foregroundStyle(.secondary).lineLimit(1).help(detail).accessibilityLabel(detail)
            Button(state == .modified || state == .replaced ? "重新复制" : "复制成品") {
                Task { await app.copy(document) }
            }.buttonStyle(.plain).foregroundStyle(CaptureTheme.accentText).disabled(app.copying)
                .frame(height: 28).fixedSize()
        }
    }
}
