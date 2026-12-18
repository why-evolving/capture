import AppKit
import SwiftUI
import CaptureCore

extension AfterFlowChecks {
    static func workspace(_ app: AppController, directory: URL) async throws -> [String] {
        var checks = try await pinning(app, directory: directory)
        checks += try await compare(app, directory: directory)
        checks += try await trim(directory: directory, board: app.clipboard)
        return checks
    }

    private static func pinning(_ app: AppController, directory: URL) async throws -> [String] {
        let pins = app.pins
        let image = SampleImage.make(width: 710, height: 436)
        let doc = CaptureDocument(image: image, style: CaptureStyle(), useStyle: false)
        let board = app.clipboard, before = app.clipboard.changeCount
        defer { pins.closeAll() }
        for _ in 0..<3 { try require(pins.show(image, document: doc, app: app), "无法同时置顶 3 张") }
        let windows = pins.panels
        let frames = windows.map(\.frame)
        try require(frames[0] != frames[1] && frames[1] != frames[2] && frames[0] != frames[2]
                    && frames.allSatisfy { $0.width >= 180 && $0.height >= 140 }, "置顶图片堆叠或小于可操作范围")
        let first = windows[0]
        let center = first.convertPoint(toScreen: CGPoint(x: first.frame.width/2, y: first.frame.height/2))
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                  wheel1: 1, wheel2: 0, wheel3: 0) else { throw Failure("无法创建本地滚轮事件") }
        event.location = CGPoint(x: center.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - center.y)
        guard let wheel = NSEvent(cgEvent: event) else { throw Failure("滚轮未转换为 AppKit 事件") }
        first.sendEvent(wheel)
        try require(first.frame.width > frames[0].width && first.frame.height > frames[0].height &&
                    windows[1].frame == frames[1], "滚轮没有独立缩放首张置顶图片")
        let zoomed = first.frame
        first.ignoresMouseEvents = true
        pins.hideAll()
        try require(windows.allSatisfy { !$0.isVisible } && pins.hiddenCount == 3, "置顶图片未全部隐藏")
        try await DeveloperChecks.snapshot(MenuView(store: app.store, app: app), name: "pins-hidden.png",
            width: 324, height: 590, appearance: .light, directory: directory)
        try require(pins.show(image, document: doc, app: app) && pins.hiddenCount == 3 &&
                    pins.panels.last?.isVisible == true && !first.isVisible, "新置顶使旧图重新出现")
        pins.revealHidden()
        try require(pins.panels.allSatisfy(\.isVisible) && pins.hiddenCount == 0 && first.ignoresMouseEvents &&
                    !windows[1].ignoresMouseEvents && first.frame == zoomed && windows[1].frame == frames[1],
                    "显示后丢失位置、缩放或穿透状态")
        pins.restoreInteraction()
        first.zoom(by: 0)
        try require(first.frame.size == frames[0].size && pins.allInteractive && board.changeCount == before, "还原尺寸或交互失败")
        doc.addAnnotation(Annotation(kind: .redact, start: UnitPoint(0, 0), end: UnitPoint(1, 1)))
        let copied = await first.copySnapshot?()
        try require(copied == true && board.data(forType: .png) == (try StyleCompositor.encode(image)),
                    "源文档改变后置顶复制没有使用原快照")
        let version = board.changeCount
        let cancelled = Task { await first.copySnapshot?() }
        cancelled.cancel()
        let result = await cancelled.value
        try require(result == false && board.changeCount == version, "取消置顶复制后仍写入剪贴板")
        pins.hideAll(); windows[1].close()
        try require(pins.count == 3 && pins.hiddenCount == 3, "关闭隐藏的参考图遗留窗口")
        pins.closeAll()
        try require(pins.count == 0 && pins.hiddenCount == 0, "关闭全部未清空隐藏状态")
        return ["pins-placement-wheel-zoom", "pins-hide-restore-clickthrough", "pins-immutable-copied-snapshot"]
    }
}

extension AfterFlowChecks {
    private static func compare(_ app: AppController, directory: URL) async throws -> [String] {
        app.clearRecent()
        defer { app.collageWindows.forEach { $0.close() } }
        let image = SampleImage.make(width: 515, height: 322)
        let a = CaptureDocument(image: image, style: StylePreset.builtIns[0].style, useStyle: true)
        let b = CaptureDocument(image: image, style: StylePreset.builtIns[2].style, useStyle: true)
        let mask = Annotation(kind: .redact, start: UnitPoint(0.08, 0.43), end: UnitPoint(0.53, 0.58))
        a.filename = "留白 · 第一版"; b.filename = "留白 · 已遮挡"
        b.addAnnotation(mask); b.showOriginal = true
        a.outputScale = 0.5
        app.remember(a); app.remember(b)
        let previous = app.clipboard.changeCount, settings = app.store.preferences
        let initial = [a.outputRevision, b.outputRevision]
        let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 660, height: 420), styleMask: [.borderless],
                             backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: CaptureLibraryView(app: app).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        panel.contentView = host
        panel.center(); panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        try await Task.sleep(for: .milliseconds(250))
        for y in [125, 225] { try await click(CGPoint(x: 46, y: y), in: panel) }
        try SelectionChecks.snapshot(host, to: directory.appendingPathComponent("recent-compare.png"))
        func compareButton() -> AnyObject? {
            host.layoutSubtreeIfNeeded(); panel.displayIfNeeded()
            return (host.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
                $0.accessibilityRole?() == .button && ($0.accessibilityTitle?() == "并排对照" || $0.accessibilityLabel?() == "并排对照")
            }
        }
        try await waitFor("最近截图并排对照按钮") { compareButton() != nil }
        try require(compareButton()?.accessibilityPerformPress?() == true, "辅助功能无法激活对照")
        try await waitFor("两图工作台") { app.collageWindows.last?.model?.preview != nil }
        guard let window = app.collageWindows.last, let view = window.contentView, let model = window.model else {
            throw Failure("并排对照未打开拼图工作台")
        }
        try require(window.contentMinSize == CGSize(width: 780, height: 540) && view.bounds.width >= 780,
                    "载入初始状态压缩了工作台：\(window.contentMinSize)，实际 \(view.bounds.size)")
        window.setContentSize(window.contentMinSize)
        let fullA = try StyleCompositor.encode(try await a.rendered())
        let fullB = try StyleCompositor.encode(try await b.rendered())
        try require(model.items.map(\.id) == [a.id, b.id] && model.options.direction == .horizontal &&
                    !model.unify && (try StyleCompositor.encode(model.items[0].image)) == fullA &&
                    (try StyleCompositor.encode(model.items[1].image)) == fullB,
                    "点击顺序、倍率或遮挡未按实际成品加入")
        try await Task.sleep(for: .milliseconds(140))
        try SelectionChecks.snapshot(view, to: directory.appendingPathComponent("compare-styled.png"))
        model.move(b.id, offset: -1)
        try require(!model.canGenerate, "新预览未生成却还能交付旧顺序")
        model.remove(a.id)
        try require(!model.canGenerate && model.items.first?.id == b.id, "拼图移除后仍能生成单图")
        model.load(.plain); model.load(.current)
        try await waitFor("连续切换版本") { !model.preparing && model.variant == .current }
        window.appearance = NSAppearance(named: .darkAqua)
        try await click(CGPoint(x: 218, y: 423), in: window)
        try await waitFor("无美化版") { model.variant == .plain && !model.preparing }
        model.undoRemoval()
        try await waitFor("无美化版预览") { model.preview != nil && model.canGenerate }
        let unstyled = try [b, a].map { try $0.delivery(for: .plain).rendered() }
        try require(model.items.map(\.id) == [b.id, a.id] && model.unify &&
                    (try model.items.map { try StyleCompositor.encode($0.image) }) == (try unstyled.map { try StyleCompositor.encode($0) }),
                    "撤销、切换版本或排序丢失遮挡与倍率")
        try SelectionChecks.snapshot(view, to: directory.appendingPathComponent("compare-plain.png"))
        let expected = try StyleCompositor.encode(CollageLayout.render(unstyled, options: model.options))
        try await click(CGPoint(x: 706, y: 500), in: window)
        try await waitFor("生成新的对照图") { app.collageWindows.isEmpty && app.lastDocument !== b }
        guard let result = app.lastDocument else { throw Failure("未生成拼图") }
        defer {
            for case let editor as CaptureEditorWindow in NSApp.windows where editor.captureDocument === result { editor.close() }
        }
        try require(result !== a && result !== b && result.useStyle && !app.canFollowPreset(in: result) &&
                    (try StyleCompositor.encode(result.original)) == expected && result.style == app.store.captureStyle &&
                    app.clipboard.changeCount == previous && settings == app.store.preferences && initial == [a.outputRevision, b.outputRevision],
                    "对照结果不一致、重复套样式或修改原文档与偏好")
        var group = [a, b]
        for _ in 0..<5 {
            let extra = CaptureDocument(image: image, style: CaptureStyle(), useStyle: false)
            app.remember(extra); group.append(extra)
        }
        app.joinRecent(group); app.joinRecent([a, a]); app.joinRecent([a])
        try require(app.collageWindows.isEmpty, "最近截图拼图接受重复、单图或超过 6 张")
        app.joinRecent(Array(group.prefix(6)))
        try await waitFor("六张步骤图") { app.collageWindows.first?.model?.canGenerate == true }
        guard let steps = app.collageWindows.first?.model else { throw Failure("六张未进入工作台") }
        try require(steps.options.direction == .vertical && steps.items.count == 6, "步骤图排列错误")
        var stray = false
        steps.generate { _ in stray = true }; app.collageWindows.first?.close()
        try await Task.sleep(for: .milliseconds(140))
        try require(!stray && app.collageWindows.isEmpty, "工作台关闭后仍交付")
        return ["collage-ordered-selection-and-ax", "collage-switch-reorder-undo-plain", "collage-new-document-style-once",
                "collage-input-limits-cancel"]
    }
}

extension AfterFlowChecks {
    private static func trim(directory: URL, board: NSPasteboard) async throws -> [String] {
        let controller = ScrollingCaptureController()
        defer { controller.cancel() }
        let source = SampleImage.make()
        guard let screen = NSScreen.main, let sample = source.cropping(to: CGRect(x: 0, y: 0, width: 912, height: 900)) else {
            throw Failure("缺少合成长图输入")
        }
        let selection = ScreenSelection(displayID: 0, rectangle: CGRect(x: 30, y: 30, width: 456, height: 450),
                                        scale: 2, screen: screen)
        var delivered = [CGImage?](), calls = 0
        let count = board.changeCount
        controller.begin(selection: selection, nextFrame: { calls += 1; return sample }) { delivered.append($0) }
        try await waitFor("长图首帧") { controller.canTrim }
        guard let panel = controller.panel else { throw Failure("没有长图控制面板") }
        func press(_ title: String) async throws {
            func button() -> AnyObject? {
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                return (panel.contentView?.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
                    $0.accessibilityRole?() == .button && $0.isAccessibilityEnabled?() == true &&
                        ($0.accessibilityTitle?() == title || $0.accessibilityLabel?() == title)
                }
            }
            try await waitFor("长图 " + title) { button() != nil }
            try require(button()?.accessibilityPerformPress?() == true, "裁剪操作不可访问：" + title)
            try await Task.sleep(for: .milliseconds(70))
        }
        panel.contentView = NSHostingView(rootView: ScrollingCaptureView(controller: controller).environment(\.accessibilityEnabled, true))
        try await press("裁头尾")
        guard let trim = controller.trim, controller.phase == .paused,
              panel.contentView?.bounds.size == CGSize(width: 396, height: ScrollTrimView.height) else { throw Failure("裁头尾没有暂停或浮窗尺寸错误") }
        panel.contentView = NSHostingView(rootView: ScrollTrimView(controller: controller, edit: trim).environment(\.accessibilityEnabled, true))
        let frozenCount = calls
        try await press("顶部多裁一行")
        try await press("底部多裁一行")
        try require(trim.range.top == 1 && trim.range.bottom == 1, "逐像素裁剪未生效")
        try await press("还原")
        try require(trim.range.remaining == sample.height, "还原改变了原始长度")
        trim.change(.top, 210)
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        try require(controller.trim == nil && controller.phase == .paused && controller.pixelSize.height == 900 &&
                    delivered.isEmpty && controller.canTrim, "退出裁头尾错误提交了长图")
        controller.beginTrim()
        guard let second = controller.trim else { throw Failure("无法再次打开头尾预览") }
        panel.contentView = NSHostingView(rootView: ScrollTrimView(controller: controller, edit: second).environment(\.accessibilityEnabled, true))
        second.change(.top, 228); second.change(.bottom, 118)
        try await press("顶部少裁一行")
        try await press("底部少裁一行")
        for appearance in [ColorScheme.light, .dark] {
            try await DeveloperChecks.snapshot(ScrollTrimView(controller: controller, edit: second),
                name: "scroll-trim-" + (appearance == .light ? "light" : "dark") + ".png",
                width: 396, height: ScrollTrimView.height, appearance: appearance, directory: directory)
        }
        try require(frozenCount == calls && second.range.top == 227 && second.range.bottom == 117 &&
                    second.range.remaining == 556 && delivered.isEmpty && count == board.changeCount, "裁头尾期间仍在采集或提前输出")
        try await press("裁剪并复制")
        controller.finish()
        try await waitFor("长图裁剪成品") { !controller.isActive }
        guard delivered.count == 1, let output = delivered[0],
              let expected = sample.cropping(to: CGRect(x: 0, y: 227, width: 912, height: 556)) else { throw Failure("未交付唯一的裁剪图") }
        let png = try StyleCompositor.encode(output)
        try require(png == (try StyleCompositor.encode(expected)), "裁头尾输出与预览行不符")
        try png.write(to: directory.appendingPathComponent("scroll-trim-result.png"))
        controller.begin(selection: selection, nextFrame: { sample }) { delivered.append($0) }
        try await waitFor("长图恢复") { controller.canTrim }
        controller.beginTrim(); controller.trim?.change(.bottom, 70)
        controller.finish(); controller.cancel()
        try await Task.sleep(for: .milliseconds(120))
        try require(delivered.count == 2 && delivered[1] == nil && !controller.isActive && controller.trim == nil,
                    "取消后仍交付裁剪图")
        return ["scroll-trim-stop-reset-resume", "scroll-trim-exact-rows-and-once", "scroll-trim-cancel-pending"]
    }
}
