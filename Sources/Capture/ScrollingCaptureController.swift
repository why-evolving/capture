import AppKit
import SwiftUI
import Combine
import CaptureCore

@MainActor
final class ScrollingCaptureController: ObservableObject {
    enum Phase { case preparing, manual, automatic, missing, paused, correcting }
    @Published private(set) var frames = 0
    @Published private(set) var status = "正在准备首帧…"
    @Published private(set) var phase = Phase.preparing
    @Published private(set) var side: ScrollSide?
    @Published private(set) var correction: ScrollCorrection?
    @Published private(set) var trim: ScrollTrimDraft?
    var canTrim: Bool { current != nil && correction == nil && trim == nil && pixelSize.height > 16 }
    var preview: CGImage? { current?.preview }
    var pixelSize: CGSize { current.map { CGSize(width: $0.canvas.image.width, height: $0.canvas.image.height) } ?? .zero }
    var isActive: Bool { completion != nil }
    var canUndo: Bool { undo != nil && correction == nil && trim == nil }
    var canRedo: Bool { redo != nil && correction == nil && trim == nil }
    private var current: Segment?
    private var undo: Segment?
    private var redo: Segment?
    private var candidate: ScrollJunction?
    private(set) var panel: NSPanel?
    private var lockObserver: NSObjectProtocol?
    private var task: Task<Void, Never>?
    private var driver: ScrollDriver?
    private var nextFrame: (() async throws -> CGImage)?
    private var completion: ((CGImage?) -> Void)?

    func begin(selection: ScreenSelection, includeCursor: Bool = false, completion: @escaping (CGImage?) -> Void) {
        guard !isActive else { return }
        let driver = ScrollDriver.live(for: selection) { [weak self] in
            guard let number = self?.panel?.windowNumber else { return nil }
            return CGWindowID(exactly: number)
        }
        begin(selection: selection, driver: driver, nextFrame: {
            guard ScrollDriver.unlocked else { throw ScrollDriver.Block.locked }
            return try await ScreenCaptureService.capture(displayID: selection.displayID, selection: selection.rectangle,
                backingScale: selection.scale, includeCursor: includeCursor)
        }, completion: completion)
        lockObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self, weak window = panel] _ in
            Task { @MainActor in
                guard let self, let window, window === self.panel, self.correction == nil, self.trim == nil else { return }
                self.pause("已暂停：" + ScrollDriver.Block.locked.message)
            }
        }
    }

    func begin(selection: ScreenSelection, driver: ScrollDriver? = nil,
               nextFrame: @escaping () async throws -> CGImage, completion: @escaping (CGImage?) -> Void) {
        guard !isActive else { return }
        self.completion = completion
        self.driver = driver
        self.nextFrame = nextFrame
        frames = 0
        side = nil
        update(.preparing, "正在准备首帧…")
        let panel = ScrollPanel(contentRect: CGRect(x: 0, y: 0, width: 396, height: 166), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.onEscape = { [weak self] in
            guard let self else { return }
            if self.trim != nil { self.cancelTrim() }
            else if self.correction != nil { self.cancelCorrection() } else { self.cancel() }
        }
        panel.title = "滚动长截图"; panel.level = .floating; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: ScrollingCaptureView(controller: self))
        let bounds = selection.screen.visibleFrame
        let crop = CGRect(x: selection.screen.frame.minX + selection.rectangle.minX,
                          y: selection.screen.frame.maxY - selection.rectangle.maxY,
                          width: selection.rectangle.width, height: selection.rectangle.height)
        let size = panel.frame.size
        let corners = [bounds.minY + 12, bounds.maxY - size.height - 12].flatMap { y in
            [bounds.maxX - size.width - 12, bounds.minX + 12].map { x in CGPoint(x:x,y:y) }
        }
        func overlap(_ point: CGPoint) -> CGFloat {
            let r = crop.intersection(CGRect(origin: point, size: size))
            return r.isNull ? 0 : r.width * r.height
        }
        if let best = corners.min(by: { overlap($0) < overlap($1) }) { panel.setFrameOrigin(best) }
        self.panel = panel; panel.orderFrontRegardless()
        collect()
    }

    private struct Segment: Sendable {
        let canvas: ScrollCanvas
        let preview: CGImage
        let side: ScrollSide?

        init(_ canvas: ScrollCanvas, side: ScrollSide? = nil) throws {
            self.canvas = canvas
            self.preview = try StyleCompositor.render(canvas.image, style: nil, previewLimit: 276)
            self.side = side
        }
    }

    private enum Reading: Sendable {
        case accepted(Segment), covered, missed(ScrollJunction), reversed

        static func read(_ frame: CGImage, canvas: ScrollCanvas?, automatic: Bool) throws -> Self {
            guard let canvas else { return .accepted(try Segment(ScrollCanvas(first: frame))) }
            let junction = try canvas.inspect(frame)
            switch junction.placement {
            case .covered: return .covered
            case .uncertain:
                guard junction.maximumRows > 0 else { throw CaptureFailure.imageTooLarge }
                return .missed(junction)
            case .extend(let side, let rows):
                guard !automatic || side == .below else { return .reversed }
                try Task.checkCancellation()
                return .accepted(try Segment(junction.join(side, rows: rows), side: side))
            }
        }
    }

    private static let manualHint = "在选区内上下慢滚，每次不超过半屏。"

    private func update(_ phase: Phase, _ status: String) {
        self.phase = phase
        self.status = status
    }

    /// Every command cancels the previous reader. No suspended operation may
    /// publish to a later session or send another scroll after cancellation.
    private func collect(automatic: Bool = false) {
        guard let nextFrame else { return }
        task?.cancel()
        task = Task {
            var idle = 0
            var auto = automatic
            do {
                while !Task.isCancelled {
                    if current?.canvas.remainingRows == 0 { throw CaptureFailure.imageTooLarge }
                    if auto {
                        guard let driver else { throw ScrollDriver.Block.unsupported }
                        try driver.advance()
                        try await Task.sleep(for: .milliseconds(460))
                        if let block = driver.unavailable() { throw block }
                    }
                    let frame = try await nextFrame()
                    try Task.checkCancellation()
                    if auto, let block = driver?.unavailable() { throw block }
                    let worker = Task.detached(priority: .userInitiated) { [canvas = current?.canvas, auto] in
                        try Reading.read(frame, canvas: canvas, automatic: auto)
                    }
                    let reading = try await withTaskCancellationHandler { try await worker.value }
                        onCancel: { worker.cancel() }
                    try Task.checkCancellation()
                    switch reading {
                    case .accepted(let segment):
                        idle = 0
                        accept(segment)
                        if !auto { update(.manual, Self.manualHint) }
                    case .covered:
                        idle += 1
                        if auto && idle >= 3 {
                            auto = false
                            update(.manual, "页面未前进，已停止自动下滚。可手动继续。")
                        } else if phase == .missing {
                            candidate = nil
                            update(.manual, Self.manualHint)
                        }
                    case .missed(let junction):
                        auto = false
                        candidate = junction
                        if phase != .missing {
                            update(.missing, "未找到重叠。请往回滚一点，或调整接缝。")
                        }
                    case .reversed:
                        pause("已暂停：页面反向移动，请检查后继续。")
                        return
                    }
                    if !auto { try await Task.sleep(for: .milliseconds(460)) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let block = error as? ScrollDriver.Block {
                    if block == .permission || block == .unsupported {
                        update(.manual, block.message)
                        collect()
                    } else { pause("已暂停：" + block.message) }
                } else if case CaptureFailure.imageTooLarge = error {
                    pause("已暂停：达到长图尺寸上限。可撤销或结束。")
                } else {
                    pause(current == nil ? "已暂停：无法读取首帧，请检查屏幕录制权限后重试。" : "已暂停：无法读取选区。可重试或复制已接好的部分。")
                }
            }
        }
    }

    private func accept(_ segment: Segment) {
        undo = current
        redo = nil
        candidate = nil
        current = segment
        side = segment.side
        frames += 1
    }

    private func pause(_ reason: String) {
        task?.cancel()
        candidate = nil
        update(.paused, reason)
    }

    func performAction() {
        guard isActive, trim == nil else { return }
        switch phase {
        case .preparing, .correcting: return
        case .manual:
            guard let driver else { status = ScrollDriver.Block.unsupported.message; return }
            guard let canvas = current?.canvas, canvas.frameHeight >= 120 else {
                status = "区域较矮，请手动上下滚动。"
                return
            }
            if let block = driver.unavailable() {
                status = block.message
                return
            }
            update(.automatic, "正在向下采集，随时可停止自动滚动。")
            collect(automatic: true)
        case .automatic:
            update(.manual, Self.manualHint)
            collect()
        case .paused:
            if current == nil { update(.preparing, "正在准备首帧…") }
            else { update(.manual, Self.manualHint) }
            collect()
        case .missing:
            guard let candidate else { return }
            task?.cancel()
            phase = .correcting
            let edit = ScrollCorrection(junction: candidate, side: side ?? .below)
            correction = edit
            replaceContent(ScrollSeamView(controller: self, edit: edit), height: ScrollSeamView.height)
        }
    }

    func moveInHistory(backward: Bool) {
        guard trim == nil, correction == nil, let destination = backward ? undo : redo else { return }
        pause(backward ? "已暂停：已撤销上一段。可恢复或继续采集。" : "已暂停：已恢复上一段。可继续采集。")
        redo = backward ? current : nil
        undo = backward ? nil : current
        current = destination
        side = destination.side
        frames += backward ? -1 : 1
    }

    func cancelCorrection() {
        guard let correction else { return }
        task?.cancel()
        correction.cancel()
        self.correction = nil
        phase = .missing
        replaceContent(ScrollingCaptureView(controller: self), height: 166)
        collect()
    }

    func applyCorrection() {
        guard let edit = correction, edit.canApply else { return }
        edit.applying = true
        let worker = Task.detached(priority: .userInitiated) { [junction = edit.junction, side = edit.side, rows = edit.rows] in
            try Segment(junction.join(side, rows: rows), side: side)
        }
        task = Task {
            do {
                let segment = try await withTaskCancellationHandler { try await worker.value }
                    onCancel: { worker.cancel() }
                try Task.checkCancellation()
                accept(segment)
                correction = nil
                update(.paused, "已暂停：手动接缝已应用。可撤销或继续采集。")
                replaceContent(ScrollingCaptureView(controller: self), height: 166)
            } catch {
                guard !Task.isCancelled else { return }
                edit.applying = false
                edit.error = "无法应用接缝，请调整新增行数或取消。"
            }
        }
    }

    private func replaceContent<V: View>(_ content: V, height: CGFloat) {
        guard let panel else { return }
        let frame = panel.frame
        let visible = panel.screen?.visibleFrame ?? frame
        let anchorTop = frame.midY > visible.midY
        panel.contentView = NSHostingView(rootView: content)
        panel.setContentSize(CGSize(width: 396, height: height))
        let y = anchorTop ? frame.maxY - panel.frame.height : frame.minY
        panel.setFrameOrigin(CGPoint(x: frame.minX, y: max(visible.minY, min(y, visible.maxY - panel.frame.height))))
    }

    func beginTrim() {
        guard canTrim, let current else { return }
        pause("已暂停：裁剪只影响本次成品。")
        let edit = ScrollTrimDraft(source: current.canvas.image)
        trim = edit
        replaceContent(ScrollTrimView(controller: self, edit: edit), height: ScrollTrimView.height)
    }

    func cancelTrim() {
        guard trim != nil else { return }
        task?.cancel()
        trim = nil
        update(.paused, "已保留未裁剪的长图。可继续采集或直接复制。")
        replaceContent(ScrollingCaptureView(controller: self), height: 166)
    }

    func finish() {
        guard let current else { return }
        guard let trim else { complete(current.canvas.image); return }
        guard !trim.applying else { return }
        trim.applying = true
        let worker = Task.detached(priority: .userInitiated) { [range = trim.range, source = trim.source] in
            try range.image(source)
        }
        task = Task {
            do {
                let result = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                   onCancel: { worker.cancel() })
                guard !Task.isCancelled, self.trim === trim else { return }
                complete(result)
            } catch {
                guard !Task.isCancelled, self.trim === trim else { return }
                trim.applying = false
                trim.error = "无法裁剪，已保留完整长图。请还原或返回。"
            }
        }
    }
    func cancel() { complete(nil) }
    private func complete(_ result: CGImage?) {
        guard let completion else { return }
        task?.cancel()
        task = nil
        correction?.cancel()
        correction = nil
        trim = nil
        driver = nil
        if let lockObserver {
            DistributedNotificationCenter.default().removeObserver(lockObserver)
            self.lockObserver = nil
        }
        nextFrame = nil
        self.completion = nil
        panel?.orderOut(nil)
        panel?.close()
        panel = nil
        undo = nil
        redo = nil
        candidate = nil
        current = nil
        completion(result)
    }
}

private final class ScrollPanel: NSPanel {
    var onEscape: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 { onEscape?(); return }
        super.sendEvent(event)
    }
}

@MainActor
final class CountdownController {
    private var panel: NSPanel?
    func show(seconds: Int, screen: NSScreen?, cancel: @escaping () -> Void) {
        if panel == nil {
            let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 270, height: 105), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
            panel.isOpaque = false; panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            let bounds = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
            panel.setFrameOrigin(CGPoint(x: bounds.midX - 135, y: bounds.maxY - 150))
            self.panel = panel
        }
        panel?.contentView = NSHostingView(rootView: CountdownView(seconds: seconds, cancel: cancel))
        panel?.orderFrontRegardless()
    }
    func dismiss() { panel?.orderOut(nil); panel?.close(); panel = nil }
}

struct CountdownView: View {
    let seconds: Int
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(seconds) 秒后截图").font(.system(size: 21, weight: .medium)).monospacedDigit()
                Text("再按截图快捷键也可取消").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button("取消", action: cancel).buttonStyle(CaptureActionStyle())
        }.frame(width: 270, height: 105).background(CaptureTheme.chrome, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(CaptureTheme.border))
    }
}
