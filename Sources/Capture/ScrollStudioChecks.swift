import AppKit
import CaptureCore
import SwiftUI

/// Local SwiftUI actions and an injected driver. No global key or wheel
/// events, no AX permission requests, no reads of another process's windows.
@MainActor enum ScrollStudioChecks {
    private typealias Failure = DeveloperChecks.CheckFailure
    static func snapshot(_ controller: ScrollingCaptureController, state: String, directory: URL) async throws {
        for appearance in [ColorScheme.light, .dark] {
            let name = "scroll-\(state)-\(appearance == .light ? "light" : "dark").png"
            if let edit = controller.correction {
                try await DeveloperChecks.snapshot(ScrollSeamView(controller: controller, edit: edit),
                    name: name, width: 396, height: ScrollSeamView.height, appearance: appearance, directory: directory)
            } else {
                try await DeveloperChecks.snapshot(ScrollingCaptureView(controller: controller),
                    name: name, width: 396, height: 166, appearance: appearance, directory: directory)
            }
        }
    }

    static func run(selection: ScreenSelection, source: CGImage, steps: Int, positions: [Int], directory: URL) async throws {
        try checkTarget()
        let controller = ScrollingCaptureController()
        defer { controller.cancel() }
        let scale = Int(selection.scale)
        let height = 180 * scale, shift = 170 * scale
        guard let first = source.cropping(to: CGRect(x: 0, y: 0, width: source.width, height: height)),
              let next = source.cropping(to: CGRect(x: 0, y: shift, width: source.width, height: height))
        else { throw Failure("接缝回归素材无效") }
        var frame = first
        var blocked: ScrollDriver.Block? = .permission
        var calls = 0, preflights = 0
        let driver = ScrollDriver(unavailable: { preflights += 1; return blocked }, step: { calls += 1; return true })
        var output: CGImage?
        controller.begin(selection: selection, driver: driver, nextFrame: { frame }) { output = $0 }
        try await ScrollingLiveChecks.wait("接缝首帧超时") { controller.frames == 1 }
        guard let panel = controller.panel, !panel.isKeyWindow,
              panel.contentView?.bounds.size == CGSize(width: 396, height: 166)
        else { throw Failure("滚动控制窗抢占焦点或尺寸错误") }

        // Enable SwiftUI's AX tree locally, keeping the actual controller,
        // panel and view hierarchy used by interactive capture.
        func prepareHost() {
            if let edit = controller.correction {
                panel.contentView = NSHostingView(rootView:
                    ScrollSeamView(controller: controller, edit: edit).environment(\.accessibilityEnabled, true))
            } else {
                panel.contentView = NSHostingView(rootView:
                    ScrollingCaptureView(controller: controller).environment(\.accessibilityEnabled, true))
            }
        }
        func button(_ name: String) -> AnyObject? {
            panel.contentView?.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            return (panel.contentView?.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
                $0.accessibilityRole?() == .button && $0.isAccessibilityEnabled?() == true &&
                    ($0.accessibilityTitle?() == name || $0.accessibilityLabel?() == name)
            }
        }
        var actions = [String]()
        func press(_ name: String) async throws {
            try await ScrollingLiveChecks.wait("长图未找到可访问按钮：" + name) { button(name) != nil }
            guard button(name)?.accessibilityPerformPress?() == true else { throw Failure("长图未响应：" + name) }
            actions.append(name)
            try await Task.sleep(for: .milliseconds(35))
        }
        // Include the transparent interior padding, not just the label. All
        // events are posted to Capture's non-activating test panel by ID.
        let hits = [(152, 96), (106, 96), (198, 96), (152, 84), (152, 108)]
        for (x, y) in hits {
            let before = preflights
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: kind, location: CGPoint(x: x, y: 166 - y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0)
                else { throw Failure("无法生成长图面板点击") }
                NSApp.postEvent(event, atStart: false)
            }
            try await ScrollingLiveChecks.wait("自动下滚按钮未命中：\(x), \(y)") { preflights > before }
        }
        prepareHost()
        try await press("自动向下滚动")
        guard calls == 0, controller.phase == .manual, controller.status.contains("权限") else {
            throw Failure("未授权不应触发自动滚动，仍须允许手动采集")
        }
        let primary = button("复制首帧")?.accessibilityFrame?()
        frame = next
        try await ScrollingLiveChecks.wait("重叠不足仍错误拼接") { controller.phase == .missing && controller.frames == 1 }
        try await snapshot(controller, state: "missing", directory: directory)
        try await press("调整接缝")
        guard controller.correction != nil,
              let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        else { throw Failure("未进入接缝面板") }
        panel.sendEvent(escape)
        guard controller.correction == nil, controller.frames == 1, controller.phase == .missing else {
            throw Failure("Esc 未退出接缝或改变了主图")
        }
        prepareHost()
        try await press("调整接缝")
        guard let edit = controller.correction else { throw Failure("无法再次打开接缝") }
        prepareHost()
        try await press("拼接方向 · 接上方")
        guard edit.side == .above else { throw Failure("切换上接失败") }
        try await press("拼接方向 · 接下方")
        func slider(_ view: NSView) -> CaptureNativeSlider? {
            if let value = view as? CaptureNativeSlider { return value }
            return view.subviews.compactMap(slider).first
        }
        guard let content = panel.contentView, let control = slider(content), edit.side == .below else {
            throw Failure("接缝滑杆缺失或未切回下接")
        }
        control.doubleValue = Double(shift - 1)
        _ = control.sendAction(control.action, to: control.target)
        try await press("增加一行")
        try await ScrollingLiveChecks.wait("步进 1 px 未更新接缝预览") { edit.rows == shift && edit.canApply }
        try await snapshot(controller, state: "seam", directory: directory)
        try await press("应用接缝")
        try await ScrollingLiveChecks.wait("校接未应用") {
            controller.frames == 2 && controller.pixelSize.height == CGFloat(height + shift)
        }
        prepareHost()
        try await press("撤销上一段")
        try await snapshot(controller, state: "paused", directory: directory)
        try await Task.sleep(for: .milliseconds(520))
        guard controller.frames == 1, controller.phase == .paused, controller.canRedo else {
            throw Failure("撤销后错误自动重加")
        }
        try await press("恢复上一段")
        try await ScrollingLiveChecks.wait("恢复后未显示复制") { button("结束并复制") != nil }
        guard let primary, let restored = button("结束并复制")?.accessibilityFrame?(),
              primary.width > 0, abs(primary.midX - restored.midX) <= 1,
              abs(primary.midY - restored.midY) <= 1 else { throw Failure("主操作切换时发生位移") }
        try await press("结束并复制")
        guard let output, output.height == height + shift, output.width == source.width,
              !controller.isActive, controller.preview == nil else { throw Failure("恢复后交付了错误的长图") }
        try await ScrollingLiveChecks.verify(output, scale: selection.scale)

        blocked = nil
        var cancelled = false
        controller.begin(selection: selection, driver: driver, nextFrame: { first }) { cancelled = $0 == nil }
        try await ScrollingLiveChecks.wait("重新开始滚动失败") { controller.frames == 1 }
        controller.performAction()
        try await ScrollingLiveChecks.wait("自动滚动未触发") { calls == 1 }
        blocked = .target
        try await ScrollingLiveChecks.wait("目标变化后仍在滚动") { controller.phase == .paused }
        blocked = nil
        controller.performAction()
        controller.performAction()
        try await ScrollingLiveChecks.wait("重新启用自动滚动失败") { calls == 2 }
        controller.cancel()
        try await Task.sleep(for: .milliseconds(600))
        guard cancelled, !controller.isActive, calls == 2 else { throw Failure("目标变化或取消后仍在投递") }

        try await checkRecovery(controller, selection: selection, first: first, next: next)
        let report: [String: Any] = ["result": "passed", "realWindowPositions": positions, "injectedSteps": steps,
            "mouseHits": hits.map { [$0.0, $0.1] }, "actions": actions, "escape": true, "manualAddedRows": shift,
            "primaryWidth": primary.width, "assembledHeight": output.height, "cancelled": cancelled]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("scroll-live-checks.json"), options: .atomic)
    }

    private static func checkTarget() throws {
        // PIDs and window IDs below are synthetic data; this function has no
        // event sender, no CGWindowList call and no access to app windows.
        let area = CGRect(x: -480, y: 140, width: 320, height: 210)
        let frame = area.insetBy(dx: -10, dy: -12)
        let pid = ProcessInfo.processInfo.processIdentifier + 1
        func info(_ id: Int, _ bounds: CGRect, owner: pid_t? = nil) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: owner ?? pid),
             kCGWindowNumber as String: NSNumber(value: id), kCGWindowLayer as String: NSNumber(value: 0),
             kCGWindowBounds as String: bounds.dictionaryRepresentation]
        }
        let window = info(45, frame)
        let popup = info(46, CGRect(x: -470, y: 160, width: 38, height: 56))
        let own = info(47, frame, owner: ProcessInfo.processInfo.processIdentifier)
        typealias Target = ScrollDriver.Target
        guard let original = Target.visible(in: area, windows: [window, popup]),
              original.windowID == 45, original.pid == pid,
              Target.visible(in: area, windows: [window], expectedID: 45) == original,
              Target.visible(in: area, windows: [window], expectedID: 48) == nil,
              Target.visible(in: area, windows: [popup, window]) == nil,
              Target.visible(in: area, windows: [own, window]) == nil,
              Target.visible(in: area, windows: [info(48, frame)]) != original,
              Target.visible(in: area, windows: [info(45, frame, owner: pid + 1)]) != original,
              Target.visible(in: area, windows: [info(45, frame.offsetBy(dx: 1, dy: 0))]) != original else {
            throw Failure("窗口身份变化、遮挡或跨窗口的自动下滚保护失效")
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let corner = CGRect(x: -470, y: 160, width: 56, height: 50)
        let control = info(49, corner, owner: ownPID)
        let centered = info(49, corner.offsetBy(dx: 130, dy: 64), owner: ownPID)
        var windows = [control, window]
        var deliveries = 0
        let driver = ScrollDriver(unavailable: {
            Target.visible(in: area, windows: windows, controlID: 49) == original ? nil : .target
        }, step: { deliveries += 1; return true })
        try driver.advance()
        guard deliveries == 1 else { throw Failure("角落的当前控制窗不应阻止大范围自动滚动") }
        for obstruction in [[centered, window], [info(49, corner), window],
                            [info(50, corner, owner: ownPID), window], [control, popup, window]] {
            windows = obstruction
            do {
                try driver.advance()
                throw Failure("自动滚动错误穿透浮窗")
            } catch ScrollDriver.Block.target { }
        }
        guard deliveries == 1 else { throw Failure("目标被遮挡时仍发送了滚动事件") }
    }

    private static func checkRecovery(_ controller: ScrollingCaptureController,
                                      selection: ScreenSelection, first: CGImage, next: CGImage) async throws {
        var attempts = 0
        var delivered: CGImage?
        controller.begin(selection: selection, nextFrame: {
            attempts += 1
            if attempts == 2 { return first }
            throw CaptureFailure.permission
        }) { delivered = $0 }
        try await ScrollingLiveChecks.wait("首帧错误未暂停") { controller.phase == .paused }
        controller.finish()
        guard controller.isActive, delivered == nil else { throw Failure("无首帧时不应结束") }
        controller.performAction()
        try await ScrollingLiveChecks.wait("重试后错误未保留首帧") {
            controller.phase == .paused && controller.frames == 1 && attempts == 3
        }
        controller.finish()
        guard delivered === first else { throw Failure("错误恢复后交付内容错误") }

        var oldReadStarted = false
        controller.begin(selection: selection, nextFrame: {
            oldReadStarted = true
            // Imitate a late, non-cooperative ScreenCaptureKit callback.
            try? await Task.detached { try await Task.sleep(for: .milliseconds(200)) }.value
            return next
        }) { _ in }
        try await ScrollingLiveChecks.wait("旧会话未开始") { oldReadStarted }
        controller.cancel()
        delivered = nil
        controller.begin(selection: selection, nextFrame: { first }) { delivered = $0 }
        try await ScrollingLiveChecks.wait("新会话无首帧") { controller.frames == 1 }
        try await Task.sleep(for: .milliseconds(260))
        controller.finish()
        guard delivered === first else { throw Failure("取消的迟到帧覆盖了新会话") }
    }
}
