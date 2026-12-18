// Launch only this checkout's signed candidate with isolated preferences. No TCC prompt,
// window enumeration outside the launched PID, physical pointer motion or general clipboard access.
import AppKit
import ApplicationServices

func fail(_ reason: String) -> Never {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(1)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let integrated = CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--verify"
guard let info = NSDictionary(contentsOf: root.appendingPathComponent("Resources/Info.plist")),
      let version = info["CFBundleShortVersionString"] as? String,
      version.range(of: "^[0-9]+([.][0-9]+){2}$", options: .regularExpression) != nil else { fail("无效版本") }
guard integrated || CommandLine.arguments.count == 2, AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
    fail("需要新的输出目录名和现有桌面自动化权限；未启动检查。")
}
let run = CommandLine.arguments.last!
guard run.range(of: "^[a-zA-Z0-9_-]{1,32}$", options: .regularExpression) != nil else { fail("无效的测试名") }
if integrated && !run.hasPrefix("verify-") { fail("需要独立的验证候选") }
let app = root.appendingPathComponent(integrated ? ".build/\(run)/Capture.app" : ".build/release-candidate-\(version)/Capture.app")
let output = root.appendingPathComponent(integrated ? "artifacts/\(run)/desktop" : "artifacts/\(version)/unlocked/\(run)")
guard Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
      app.standardizedFileURL == app.resolvingSymlinksInPath().standardizedFileURL else { fail("候选版本或路径不匹配") }
guard !FileManager.default.fileExists(atPath: output.path) else { fail("请使用空白的测试目录") }
// An accessory app and a command-line driver may both be backgrounded between
// stages. Do not defer test input behind App Nap or keep a sleeping Mac awake.
let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                      reason: "Capture isolated desktop checks")
defer { ProcessInfo.processInfo.endActivity(activity) }
let started = ProcessInfo.processInfo.systemUptime
func trace(_ message: String) {
    print(String(format: "%.3f s", ProcessInfo.processInfo.systemUptime - started), message)
    fflush(stdout)
}
let launch = NSWorkspace.OpenConfiguration()
launch.createsNewApplicationInstance = true
launch.arguments = ["--self-check", output.path, "--desktop-controls"]
var candidate: NSRunningApplication?
NSWorkspace.shared.openApplication(at: app, configuration: launch) { running, error in
    guard let running, running.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path else {
        fail("无法启动候选：\(error?.localizedDescription ?? "路径不匹配")")
    }
    candidate = running
}
let deadline = Date().addingTimeInterval(60)
while candidate == nil, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
guard let candidate else { fail("启动超时") }
trace("已启动隔离候选")
let pid = candidate.processIdentifier
let application = AXUIElementCreateApplication(pid)
AXUIElementSetMessagingTimeout(application, 1)
func attribute(_ e: AXUIElement, _ key: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(e, key as CFString, &value) == .success else { return nil }
    return value
}
func buttons() -> [(AXUIElement, String)] {
    var found: [(AXUIElement, String)] = []
    func visit(_ e: AXUIElement, depth: Int) {
        guard depth < 14 else { return }
        if attribute(e, "AXRole") as? String == "AXButton" {
            let names = ["AXTitle", "AXDescription"].compactMap { attribute(e, $0) as? String }
            for name in names where !name.isEmpty { found.append((e, name)) }
        }
        for child in attribute(e, "AXChildren") as? [AXUIElement] ?? [] { visit(child, depth: depth + 1) }
    }
    for window in attribute(application, "AXWindows") as? [AXUIElement] ?? [] { visit(window, depth: 0) }
    // A status popover can be under the menu bar item rather than AXWindows.
    if let menu = attribute(application, "AXExtrasMenuBar"), CFGetTypeID(menu) == AXUIElementGetTypeID() {
        visit(menu as! AXUIElement, depth: 0)
    }
    return found
}
func button(_ name: String) -> AXUIElement {
    var controls: [(AXUIElement, String)] = []
    for _ in 0..<30 {
        controls = buttons()
        if let pair = controls.first(where: { $0.1 == name && (attribute($0.0, "AXEnabled") as? Bool) == true }) {
            return pair.0
        }
        Thread.sleep(forTimeInterval: 0.06)
    }
    fail("缺少可用按钮 \(name)，候选窗口按钮：\(controls.map { $0.1 })")
}
func press(_ name: String) {
    guard AXUIElementPerformAction(button(name), kAXPressAction as CFString) == .success else { fail("无法按下 " + name) }
}
func checkValue(_ name: String, _ expected: String) {
    let item = button(name)
    for _ in 0..<20 {
        if attribute(item, "AXValue") as? String == expected { return }
        Thread.sleep(forTimeInterval: 0.04)
    }
    fail("快捷键框未向辅助功能提供预期状态：" + expected)
}
// Function key events must carry maskSecondaryFn for macOS to route them as Carbon hotkeys.
let chord: CGEventFlags = [.maskAlternate, .maskCommand, .maskShift, .maskSecondaryFn]
func key(_ code: CGKeyCode, flags: CGEventFlags = [], global: Bool = false) {
    guard !candidate.isTerminated else { fail("投递 \(last) 前候选已退出") }
    guard let running = NSRunningApplication(processIdentifier: pid),
          running.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path,
          candidate.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path else {
        fail("投递 \(last) 前候选进程或应用路径不匹配")
    }
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
          session["CGSSessionScreenIsLocked"] as? Bool != true else { fail("投递 \(last) 前桌面已锁定或会话不可用") }
    let source = CGEventSource(stateID: .privateState)
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { fail("无法创建测试按键") }
        event.flags = flags
        // Only F17/F19, after registration was confirmed by the launched process.
        if global {
            guard (code == 64 || code == 80) && flags == chord else { fail("非测试组合键") }
            if down { trace("投递测试组合键：\(last)") }
            event.post(tap: .cgSessionEventTap)
        } else { event.postToPid(pid) }
        Thread.sleep(forTimeInterval: 0.06)
    }
}
var lastMenuState = ""
func statusItem() -> AXUIElement? {
    var raw: CFTypeRef?
    let code = AXUIElementCopyAttributeValue(application, "AXExtrasMenuBar" as CFString, &raw)
    var items: [AXUIElement] = []
    if let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
        items = attribute(raw as! AXUIElement, "AXChildren") as? [AXUIElement] ?? []
    }
    let enabled = items.filter { attribute($0, "AXEnabled") as? Bool == true }
    let state = "AX \(code.rawValue) · 菜单项 \(items.count) · 可用 \(enabled.count) · 活动 \(candidate.isActive)"
    if lastMenuState != state { lastMenuState = state; trace(state) }
    return items.count == 1 ? enabled.first : nil
}
func openStatusMenu() {
    // The accessory app may signal activation before AppKit attaches its item to AX.
    // Wait for the unique, enabled item. Never repeat an attempted press: it toggles the popover.
    for _ in 0..<60 {
        guard !candidate.isTerminated else { fail("菜单栏就绪前候选已退出") }
        if let item = statusItem() {
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
                  session["CGSSessionScreenIsLocked"] as? Bool != true else { fail("点菜单前桌面已锁定或会话不可用") }
            let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
            guard result == .success else { fail("无法按下候选的菜单栏图标，AX 结果 \(result.rawValue)") }
            trace("已点按候选菜单栏图标")
            return
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    fail("候选菜单栏图标未就绪")
}
var last = ""
let stage = output.appendingPathComponent("stage")
var openedInitialMenu = false
while !candidate.isTerminated, Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    if FileManager.default.fileExists(atPath: output.appendingPathComponent("checks-failure.json").path) {break}
    // An accessory app may remain inactive until its status item is clicked.
    // Press the candidate's own menu once, even when it launches in the background.
    // Do not send the shortcut until both the in-app focus check and AX pass.
    if !openedInitialMenu, last.isEmpty, statusItem() != nil {
        openStatusMenu()
        openedInitialMenu = true
    }
    guard let name = try? String(contentsOf: stage, encoding: .utf8), last != name else { continue }
    last = name
    let written = try stage.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    let age = written.map { -$0.timeIntervalSinceNow } ?? -1
    trace("\(name) · 指令等待 \(Int(age * 1000)) ms")
    switch last {
    case "menu":
        if !openedInitialMenu { openStatusMenu() }
        _ = button("设置")
        // Controls are already available to AX while the popover is animating.
        // Deliver ⌘, only after focus has settled on the candidate.
        let requiredSamples = 5
        var stable = 0
        for _ in 0..<32 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if candidate.isActive && attribute(application, "AXFocusedWindow") != nil {
                stable += 1
                if stable == requiredSamples { break }
            } else { stable = 0 }
        }
        guard stable == requiredSamples else { fail("候选菜单未获得稳定焦点") }
        key(43, flags: .maskCommand)
    case "edit-capture": press("区域截图快捷键")
    case "escape":
        checkValue("区域截图快捷键", "按下快捷键…")
        key(53)
    case "edit-recording":
        checkValue("区域截图快捷键", "⌥⇧⌘F17")
        press("录屏与停止快捷键")
    case "bind":
        checkValue("录屏与停止快捷键", "按下快捷键…")
        key(80, flags: chord)
    case "close-settings":
        checkValue("录屏与停止快捷键", "⌥⇧⌘F19")
        key(13, flags: .maskCommand)
    case "capture", "cancel", "select": key(64, flags: chord, global: true)
    case "record", "stop": key(80, flags: chord, global: true)
    case "enter", "confirm": key(36)
    case "preview":
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let action = reduced ? "播放动图" : "暂停动图"
        let after = reduced ? "暂停动图" : "播放动图"
        _ = button("复制 GIF")
        _ = button(action)
        Thread.sleep(forTimeInterval: 0.6)
        press(action)
        _ = button(after)
        key(49)
        _ = button(action)
        key(13, flags: .maskCommand)
        for _ in 0..<25 {
            if !buttons().contains(where: { $0.1 == "复制 GIF" }) { break }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard !buttons().contains(where: { $0.1 == "复制 GIF" }) else { fail("无法关闭 GIF 窗口") }
        openStatusMenu()
        press("最近录屏与 GIF")
        press("预览")
        press("复制 GIF")
        try Data().write(to: output.appendingPathComponent("transport-ok"), options: .atomic)
    default: fail("意外测试阶段")
    }
}
let url = output.appendingPathComponent("desktop-controls.json")
guard let data = try? Data(contentsOf: url), let report = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      report["result"] as? String == "passed", (report["checks"] as? [String])?.count == 10, last == "preview"
else {
    if let failure = try? Data(contentsOf: output.appendingPathComponent("checks-failure.json")),
       let item = try? JSONSerialization.jsonObject(with: failure) as? [String: Any], let error = item["error"] as? String {
        fail(error)
    }
    fail("桌面自动化未完成，请检查对应目录的失败报告")
}
print("桌面快捷键和辅助功能操作通过")
