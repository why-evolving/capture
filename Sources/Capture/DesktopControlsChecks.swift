import AppKit
import CaptureCore
import UniformTypeIdentifiers

/// Companion to scripts/check-desktop.swift. Only the external runner posts key events.
/// Uses isolated preferences and temporary global Carbon registrations.
@MainActor enum DesktopControlsChecks {
    static func run(app: AppController, directory: URL) async throws {
        guard CGPreflightScreenCaptureAccess(),
              (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool != true
        else { throw DeveloperChecks.CheckBlocked("桌面检查需要解锁和现有屏幕录制授权") }

        let c = app.recording
        guard c.clipboard === app.clipboard, app.clipboard.name != .general else {
            throw DeveloperChecks.CheckFailure("录屏检查必须使用隔离剪贴板")
        }
        let own = try await QuickRecordingChecks.prepareSample(c)
        defer { own.close() }
        guard let selectionContext = c.selectionContext else {
            throw DeveloperChecks.CheckFailure("没有隔离选区样例")
        }
        app.selectionContext = selectionContext
        let modifiers: UInt32 = (1 << 8) | (1 << 9) | (1 << 11)
        let screenshot = Shortcut(keyCode: 64, modifiers: modifiers, keyLabel: "F17")
        let original = Shortcut(keyCode: 79, modifiers: modifiers, keyLabel: "F18")
        let replacement = Shortcut(keyCode: 80, modifiers: modifiers, keyLabel: "F19")
        app.store.update {
            $0.hasLaunched = true
            $0.shortcut = screenshot
            $0.automaticStyle = false
            var capture = CaptureOptions()
            capture.delay = 10
            $0.captureOptions = capture
        }
        c.options.shortcut = original
        c.options.format = .gif
        c.options.gifQuality = .clear
        c.options.gifLimit = 15
        c.options.microphone = false
        c.options.computerAudio = false
        c.options.includeCursor = false
        c.options.countdown = 0
        c.options.adjustBeforeRecording = true
        app.start()
        guard app.store.shortcutError == nil, app.store.recordingShortcutError == nil else {
            throw DeveloperChecks.CheckBlocked("临时组合键不可用")
        }
        var checks = [String]()
        func signal(_ name: String) throws {
            try Data(name.utf8).write(to: directory.appendingPathComponent("stage"), options: .atomic)
        }
        func wait(_ name: String, seconds: Int = 6, until condition: () -> Bool) async throws {
            for _ in 0..<(seconds * 50) {
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw DeveloperChecks.CheckFailure("桌面交互未完成：" + name)
        }
        // AX runs against this process only. Never take an image of the surrounding menu bar.
        NSApp.activate(ignoringOtherApps: true)
        try await wait("激活应用") { NSApp.isActive }
        try signal("menu")
        try await wait("从菜单栏进入设置") { NSApp.keyWindow?.title == "Capture 设置" }
        checks.append("status-menu-settings")
        try signal("edit-capture")
        try await wait("点选截图快捷键") { app.recordingShortcut }
        try signal("escape")
        try await wait("取消录入") { !app.recordingShortcut }
        guard app.store.preferences.shortcut == screenshot else {
            throw DeveloperChecks.CheckFailure("取消改变快捷键")
        }
        checks.append("shortcut-escape")
        try signal("edit-recording")
        try await wait("点选录屏快捷键") { app.recordingShortcut }
        try signal("bind")
        try await wait("录入录屏快捷键") { !app.recordingShortcut && c.options.shortcut == replacement }
        guard app.store.shortcutError == nil, app.store.recordingShortcutError == nil else {
            throw DeveloperChecks.CheckFailure("快捷键恢复失败")
        }
        checks.append("shortcut-rebind")
        try signal("close-settings")
        try await wait("关闭设置") { !NSApp.windows.contains { $0.isVisible && $0.title == "Capture 设置" } }

        // Cancel the delayed capture, then confirm a new one using only generated frames.
        defer { app.cancelCapture() }
        try signal("capture")
        try await wait("截图组合键") { app.countdownSeconds > 0 }
        try signal("cancel")
        try await wait("再次按截图组合键取消", seconds: 2) { !app.busy && app.countdownSeconds == 0 }
        checks.append("global-capture-and-cancel")
        func selectSample(in view: SelectionView) throws {
            guard let window = view.window, window.isKeyWindow, view.frozenFrame != nil else {
                throw DeveloperChecks.CheckFailure("选区缺少冻结帧或键盘焦点")
            }
            func mouse(_ type: NSEvent.EventType, _ p: CGPoint) {
                guard let event = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil),
                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
                window.sendEvent(event)
            }
            let start = CGPoint(x: 100, y: 110), end = CGPoint(x: 500, y: 350)
            mouse(.leftMouseDown, start)
            mouse(.leftMouseDragged, end)
            mouse(.leftMouseUp, end)
            guard view.rectangle == CGRect(x: 100, y: 110, width: 400, height: 240) else {
                throw DeveloperChecks.CheckFailure("快捷键后选区错误")
            }
        }
        app.store.update { $0.captureOptions = CaptureOptions() }
        try signal("select")
        try await wait("截图选区获得焦点") { NSApp.keyWindow?.contentView is SelectionView }
        guard let selection = NSApp.keyWindow?.contentView as? SelectionView else {
            throw DeveloperChecks.CheckFailure("未进入截图选区")
        }
        try selectSample(in: selection)
        let scale = selection.scale
        try signal("confirm")
        try await wait("回车确认截图") { !app.busy && app.lastDocument != nil && !app.copying }
        guard let png = app.clipboard.data(forType: .png), let bitmap = NSBitmapImageRep(data: png),
              bitmap.pixelsWide == Int(400 * scale), bitmap.pixelsHigh == Int(240 * scale) else {
            throw DeveloperChecks.CheckFailure("截图未按原始像素写入隔离剪贴板")
        }
        try png.write(to: directory.appendingPathComponent("shortcut-capture.png"))
        checks.append("global-capture-return-private-copy")
        try signal("record")
        try await wait("新录屏组合键打开选区") { c.phase == .selecting && !c.selectionViewsForChecks.isEmpty }
        guard let view = c.selectionViewsForChecks.first(where: { $0.window?.isKeyWindow == true }) else {
            throw DeveloperChecks.CheckFailure("录屏选区未获得键盘焦点")
        }
        try selectSample(in: view)
        guard c.quickReady else { throw DeveloperChecks.CheckFailure("录屏选区未就绪") }
        try signal("enter")
        try await wait("回车启动录屏") { c.isRecording }
        checks.append("global-record-selection-return")
        // Intentionally cover the generated window. Any leaked HUD will break the solid fills.
        let hud = try RecordingChecks.visibleHUD(for: c)
        hud.setFrameOrigin(NSPoint(x: own.frame.midX - hud.frame.width/2, y: own.frame.midY - hud.frame.height/2))
        hud.orderFrontRegardless()
        guard hud.frame.contains(NSPoint(x: own.frame.midX, y: own.frame.midY)) else {
            throw DeveloperChecks.CheckFailure("浮窗没有覆盖样例")
        }
        try await Task.sleep(for: .milliseconds(500))
        own.backgroundColor = .systemRed
        own.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(600))
        try signal("stop")
        try await wait("快捷键停止并预览", seconds: 12) {
            c.result?.completed == true && NSApp.windows.contains { $0.title == "GIF 已完成" && $0.isVisible }
        }
        guard let result = c.result else { throw DeveloperChecks.CheckFailure("缺少 GIF 成品") }
        let info = try await Task.detached { try RecordingGIF.inspect(result.url) }.value
        guard result.options.gifProfile == .clear, result.options.gifSeconds == 15,
              info.width * 3 == info.height * 5, info.frameCount >= 2, info.duration < 5,
              !result.options.microphone, !result.options.computerAudio else {
            throw DeveloperChecks.CheckFailure("未提前停止或未生成无声动图")
        }
        checks.append("global-stop-silent-gif")
        try await Task.detached { try verifyUnobscuredFrames(result.url) }.value
        checks.append("overlay-not-in-gif")
        try signal("preview")
        try await wait("播放按钮和读屏名称") {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent("transport-ok").path)
        }
        checks.append("accessibility-preview-and-transport")
        try await wait("从最近作品复制 GIF") { c.copyFeedback == "动图已复制" && !c.fileBusy }
        let data = try await Task.detached { try Data(contentsOf: result.url) }.value
        guard app.clipboard.data(forType: .init(UTType.gif.identifier)) == data,
              app.clipboard.string(forType: .fileURL) == result.url.absoluteString else {
            throw DeveloperChecks.CheckFailure("复制的 GIF 或文件链接与刚录制的成品不一致")
        }
        checks.append("recent-gif-private-copy")
        let report: [String: Any] = [
            "size": [info.width, info.height], "limit": result.options.gifSeconds,
            "profile": result.options.gifProfile.rawValue, "generalClipboardModified": false,
            "checks": checks, "result": "passed", "duration": info.duration, "frames": info.frameCount,
            "systemReduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "voiceOver": NSWorkspace.shared.isVoiceOverEnabled, "hardwareMicrophoneCaptured": false,
            "scope": "Temporary registered keys, AX actions, application-local mouse drag, own generated window only"
        ]
        try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("desktop-controls.json"))
    }

    // Sample the centre band where the white transport panel overlaps both the red
    // and blue phases. Validate every frame including duplicates and compressed holds.
    private nonisolated static func verifyUnobscuredFrames(_ url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let context = CGContext(data: nil, width: 80, height: 48, bitsPerComponent: 8,
                                      bytesPerRow: 320, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw DeveloperChecks.CheckFailure("无法检查生成的动图")
        }
        var red = false, blue = false
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil)
            else { throw DeveloperChecks.CheckFailure("无法读取动图帧") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 48))
            for y in 19...28 {
                for x in 4...75 {
                    let offset = 320*y + 4*x
                    let difference = Int(pixels[offset]) - Int(pixels[offset+2])
                    if difference > 100 { red = true }
                    else if difference < -100 { blue = true }
                    else { throw DeveloperChecks.CheckFailure("录制浮窗覆盖了成品，帧 \(index)") }
                }
            }
        }
        guard red && blue else { throw DeveloperChecks.CheckFailure("录制中没有捕获两种样例画面") }
    }
}
