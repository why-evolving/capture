import AppKit
import SwiftUI
import CaptureCore

/// A pin displays pixels captured at creation, never a live document or its current editor.
final class ReferencePanel: NSPanel {
    var initialSize = CGSize.zero
    var copySnapshot: (() async -> Bool)?
    static let footer: CGFloat = 42

    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, let contentView, !ignoresMouseEvents {
            let p = event.window == nil ? convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
            if p.y >= Self.footer, p.y < contentView.bounds.height {
                guard event.momentumPhase.isEmpty else { return }
                let amount = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.09)
                guard abs(amount) > 0.0001 else { return }
                zoom(by: exp(max(-0.22, min(0.22, amount))), at: p)
                return
            }
        }
        super.sendEvent(event)
    }
    func zoom(by factor: CGFloat, at location: CGPoint? = nil) {
        guard let screen = screen ?? NSScreen.main, let contentView else { return }
        let chrome = frame.height - contentView.bounds.height + Self.footer
        let minFrame = frameRect(forContentRect: CGRect(origin: .zero, size: contentMinSize)).size
        let pivot = location.map { CGPoint(x: $0.x, y: $0.y - Self.footer) } ?? CGPoint(x: frame.width / 2, y: (frame.height - chrome) / 2)
        let next: CGRect
        if factor == 0 {
            next = constrainFrameRect(CGRect(x: frame.midX - initialSize.width / 2, y: frame.midY - initialSize.height / 2,
                                             width: initialSize.width, height: initialSize.height), to: screen)
        } else {
            next = PinPlacement.zoom(frame, factor: factor, pivot: pivot, chrome: chrome,
                                     minimum: minFrame, screen: screen.visibleFrame)
        }
        if next != frame { setFrame(next, display: true) }
    }
}

@MainActor
final class PinController: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var panels: [ReferencePanel] = []
    @Published private var hidden: Set<ObjectIdentifier> = []
    var hiddenCount: Int { hidden.count }
    var count: Int { panels.count }
    var allInteractive: Bool { panels.allSatisfy { !$0.ignoresMouseEvents } }
    @discardableResult
    func show(_ image: CGImage, document: CaptureDocument, app: AppController) -> Bool {
        guard count < 8 else { return false }
        let width = min(600, max(240, Double(image.width) / 2))
        let height = min(600, max(160, width * Double(image.height) / Double(image.width)))
        let window = ReferencePanel(contentRect: CGRect(x: 0, y: 0, width: width, height: height + ReferencePanel.footer),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "置顶 · " + document.filename
        window.level = .floating; window.hidesOnDeactivate = false; window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false; window.backgroundColor = .clear
        window.contentMinSize = CGSize(width: 180, height: 140); window.delegate = self
        window.copySnapshot = { [weak app] in await app?.copyPinnedImage(image) ?? false }
        let host = NSHostingView(rootView: PinnedImageView(image: image,
            copy: { [weak window] in await window?.copySnapshot?() ?? false }, close: { [weak window] in window?.close() },
            clickThrough: { [weak self, weak window] in self?.objectWillChange.send(); window?.ignoresMouseEvents = true },
            zoom: { [weak window] factor in window?.zoom(by: factor) }))
        host.sizingOptions = []
        window.contentView = host
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main {
            let rect = PinPlacement.next(window.frame.size, on: screen.visibleFrame, avoiding: panels.map(\.frame))
            window.setFrame(rect, display: false)
        } else { window.center() }
        window.initialSize = window.frame.size
        panels.append(window)
        window.orderFrontRegardless()
        return true
    }
    func enableClickThrough() { objectWillChange.send(); panels.forEach { $0.ignoresMouseEvents = true } }
    func restoreInteraction() { objectWillChange.send(); panels.forEach { $0.ignoresMouseEvents = false } }
    func hideAll() {
        hidden = Set(panels.map(ObjectIdentifier.init))
        panels.forEach { $0.orderOut(nil) }
    }
    func revealHidden() {
        for window in panels where hidden.contains(ObjectIdentifier(window)) {
            if !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(window.frame) }), let screen = NSScreen.main {
                window.setFrame(PinPlacement.next(window.frame.size, on: screen.visibleFrame, avoiding: panels.map(\.frame)), display: false)
            }
            window.orderFrontRegardless()
        }
        hidden.removeAll()
    }
    func closeAll() {
        let current = panels
        panels.removeAll(); hidden.removeAll()
        current.forEach { $0.close() }
    }
    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? ReferencePanel {
            hidden.remove(ObjectIdentifier(window))
            panels.removeAll { $0 === window }
        }
    }
}

struct PinMenu: View {
    @ObservedObject var pins: PinController
    var body: some View {
        Menu {
            if pins.hiddenCount > 0 {
                Button("显示隐藏的 \(pins.hiddenCount) 张") { pins.revealHidden() }
            }
            if pins.hiddenCount < pins.count {
                Button("暂时隐藏全部") { pins.hideAll() }
            }
            Button("恢复全部交互") { pins.restoreInteraction() }.disabled(pins.allInteractive)
            Divider()
            Button("关闭全部") { pins.closeAll() }
        } label: {
            StudioLabel(pins.hiddenCount == 0 ? "置顶图片" : "置顶图片 · 已隐藏 \(pins.hiddenCount)", systemImage: "pin")
                .frame(height: 28)
        }.menuStyle(.borderlessButton).fixedSize().accessibilityLabel("置顶图片管理").disabled(pins.count == 0)
    }
}
