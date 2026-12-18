import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CaptureCore

/// Production controls and generated pixels, without a screen read or a shared pasteboard.
@MainActor
enum AfterFlowChecks {
    typealias Failure = DeveloperChecks.CheckFailure

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message) }
    }
    static func run(directory: URL) async throws -> [String] {
        let scratch = directory.appendingPathComponent("after-flow-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let settings = scratch.appendingPathComponent("settings.json")
        let store = AppStore(url: settings)
        store.update { $0.showThumbnail = false }
        let app = AppController(store: store, clipboard: board, libraryDirectory: scratch.appendingPathComponent("history"),
                                recordingDirectory: scratch.appendingPathComponent("media"))
        defer { app.stop() }
        var checks = try await presets(app, settings: settings, directory: directory)
        checks += try await copyVariants(app, scratch: scratch, directory: directory)
        checks += try pan(directory: directory, board: board)
        checks += try await ContentFitChecks.benchmark(directory)
        checks += try await workspace(app, directory: directory)
        checks += try await reading(app, directory: directory)
        let data = try JSONSerialization.data(withJSONObject: ["result": "passed", "checks": checks,
            "generalClipboardModified": false, "screenCaptureAttempted": false], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: directory.appendingPathComponent("after-flow-checks.json"))
        return checks
    }

    static func click(_ point: CGPoint, in window: NSWindow) async throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("无法构造本地点击") }
            window.sendEvent(event)
        }
        try await Task.sleep(for: .milliseconds(160))
    }

    private static func presets(_ app: AppController, settings: URL, directory: URL) async throws -> [String] {
        guard let screen = NSScreen.main else { throw Failure("缺少选区显示器") }
        let store = app.store, board = app.clipboard
        let sample = SampleImage.make(width: 700, height: 438)
        let frame = try FrozenFrame(image: sample, pointSize: CGSize(width: sample.width, height: sample.height))
        let rect = CGRect(origin: .zero, size: frame.pointSize)
        let dusk = StylePreset.builtIns[0], dark = StylePreset.builtIns[2], salt = StylePreset.builtIns[3]
        func selection(_ prefs: AppStore) -> ScreenSelection {
            let appearance = prefs.nextAppearance
            return ScreenSelection(displayID: 0, rectangle: rect, scale: 1, screen: screen, appearance: appearance, frozenFrame: frame)
        }
        // A stored ID alone is not acceptance: a stale selection or style lookup
        // can still produce a different file. Compare actual bytes on the private board.
        @discardableResult
        func next(_ expected: StylePreset?, from preferences: AppStore? = nil) async throws -> CaptureDocument {
            let version = board.changeCount
            try await app.acceptMarked(selection(preferences ?? store))
            guard let result = app.lastDocument, result.useStyle == (expected != nil),
                  expected == nil || result.selectedPresetID == expected?.id,
                  board.changeCount != version, let actual = board.data(forType: .png) else {
                throw Failure("下一张缺少预期样式、身份或 PNG")
            }
            let reference = try await Task.detached(priority: .userInitiated) {
                try StyleCompositor.encode(StyleCompositor.render(sample, style: expected?.style))
            }.value
            try require(actual == reference, "下一张成品与「\(expected?.name ?? "普通截图")」不符")
            return result
        }
        func choose(_ preset: StylePreset?, once: Bool = false, after other: StylePreset? = nil, padding: Double? = nil) throws -> ScreenSelection {
            var result = selection(store)
            let chooser = SelectionView(frame: rect)
            chooser.adjustable = true; chooser.stagePreset = { store.stagePreset($0) }
            chooser.configureStyles(presets: store.presets, appearance: result.appearance, confirmTitle: "复制截图")
            let root = chooser.toolbar.styles.menu
            guard let menu = once ? root?.item(withTitle: "仅本次应用")?.submenu : root,
                  let item = menu.items.firstIndex(where: { $0.title == (preset?.name ?? "普通截图（不美化）") }) else {
                throw Failure("选区菜单缺少预设")
            }
            if let other, let previous = menu.items.firstIndex(where: { $0.title == other.name }) {
                menu.performActionForItem(at: previous)
            }
            menu.performActionForItem(at: item)
            if let padding {
                let slider = chooser.toolbar.inspector.padding
                slider.doubleValue = padding
                try require(slider.sendAction(slider.action, to: slider.target), "没有应用选区微调")
            }
            result.appearance = chooser.outputAppearance
            return result
        }
        try await app.acceptMarked(selection(store))
        guard let first = app.lastDocument else { throw Failure("缺少捕获结果") }
        let previous = board.changeCount
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil); window.close() }
        let host = NSHostingView(rootView: EditorView(document: first, store: store, app: app).frame(width: 900,height: 640))
        window.contentView = host
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        try await click(CGPoint(x: 840,y: 458), in: window)
        try require(first.style == dark.style && store.defaultPreset?.id == dark.id && store.preferences.defaultPresetID == dusk.id &&
                    board.changeCount == previous, "点击第三个预设没有独立记住，或误写剪贴板")
        try await DeveloperChecks.snapshot(EditorView(document:first, store:store, app:app), name:"follow-editor.png",
                                           width:900, height:640, appearance:.light, directory:directory)
        window.orderOut(nil)
        let reference = try StyleCompositor.encode(try await first.rendered())
        try reference.write(to: directory.appendingPathComponent("follow-reference.png"))
        for i in 1...4 {
            if i == 4 { store.flush() }
            let prefs = i == 4 ? AppStore(url: settings) : store
            try await app.acceptMarked(selection(prefs))
            guard let actual = board.data(forType: .png), actual == reference else { throw Failure("第 \(i) 张成品未沿用第三项") }
            let decoded = try StyleCompositor.decode(actual)
            try require(decoded.width == 892 && decoded.height == 670, "连截输出未保留深色顶栏与原始像素")
            let name = i == 4 ? "follow-after-reload" : "follow-capture-\(i)"
            try actual.write(to:directory.appendingPathComponent(name + ".png"))
        }
        // The next native process must load exactly the on-disk choice made above.
        let folder = directory.appendingPathComponent("relaunch", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try BoundedFile.read(settings, limit: 2 * 1024 * 1024)
            .write(to: folder.appendingPathComponent("settings.json"), options: .atomic)
        try await chooseInEditor(salt, using: app)
        let latest = try await next(salt)
        guard let saltCapture = board.data(forType: .png) else { throw Failure("没有菜单改选的 PNG") }
        try saltCapture.write(to: directory.appendingPathComponent("follow-all-salt.png"))
        try require(app.applyPreset(dark, to: latest) && store.defaultPreset == dark, "菜单切换后不能再次沿用")
        try await app.acceptMarked(choose(nil))
        try require(app.lastDocument?.useStyle == false && store.defaultPreset?.id == dark.id, "普通截图清除了预设记忆")
        try await app.acceptMarked(choose(salt, once:true))
        try require(app.lastDocument?.style == salt.style && store.defaultPreset?.id == dark.id, "仅本次应用影响了下一张")
        var pending = try choose(salt, after: dusk)
        pending.intent = .recognize
        try await app.acceptMarked(pending)
        try require(board.string(forType: .string)?.isEmpty == false && store.defaultPreset == dark,
                    "仅取文字却改了下次预设")
        let boardVersion = board.changeCount
        for intent in [SelectionAction.inspect, .recordArea, .recordGIF] {
            pending.intent = intent
            do { try await app.acceptMarked(pending); throw Failure("非截图任务却交付了图片") }
            catch is CancellationError {}
        }
        pending.intent = .privacy
        let review = app.privacyReview, scanner = review.scanner
        review.scanner = { _ in [] }
        let privacy = Task { [pending] in try await app.acceptMarked(pending) }
        try await waitFor("预设隐私核对") { review.window != nil && review.stage == .choosing }
        review.cancel(); review.scanner = scanner
        do { try await privacy.value; throw Failure("取消核对却完成交付") }
        catch is CancellationError {}
        try require(store.defaultPreset == dark && board.changeCount == boardVersion, "任务切换或取消核对污染预设或剪贴板")
        pending.intent = .save
        do { try await app.acceptMarked(pending, choose: { _ in nil }); throw Failure("取消另存却完成交付") }
        catch is CancellationError {}
        try require(store.defaultPreset?.id == dark.id, "另存取消污染预设")
        do {
            try await app.acceptMarked(pending, choose: { _ in settings.deletingLastPathComponent() })
            throw Failure("选区另存把目录作为文件写入")
        } catch let failure as Failure { throw failure }
          catch { try require(store.defaultPreset == dark && board.changeCount == boardVersion, "失败的另存污染预设或剪贴板") }
        let url = settings.deletingLastPathComponent().appendingPathComponent("saved.png")
        try await app.acceptMarked(pending, choose: { _ in url })
        try require(store.defaultPreset?.id == salt.id && FileManager.default.fileExists(atPath:url.path), "另存没有记住选区预设")
        try await next(salt)
        var pinned = try choose(dusk, after: dark); pinned.intent = .pin
        try await app.acceptMarked(pinned); app.closePins()
        try require(store.defaultPreset?.id == dusk.id,"置顶未记住选区预设")
        try await next(dusk)
        try await app.acceptMarked(choose(dark, after: salt, padding: 114))
        guard var live = app.lastDocument else { throw Failure("没有新截图") }
        try require(live.style.padding == 114 && store.defaultPreset == dark && store.captureStyle.padding != 114,
                    "多次选预设后没有记住第三项，或微调写入下一张")
        live = try await next(dark)
        let stale = try choose(salt)
        app.applyPreset(dark, to: live)
        store.commitPreset(stale.appearance?.choice)
        app.applyPreset(salt,to:live,thisImageOnly:true)
        var temporary = live.style; temporary.windowTitle = "临时标题"; temporary.radius = 7
        live.change(style: temporary, enabled: false)
        try require(live.addAnnotation(Annotation(kind:.redact,start:UnitPoint(0.1,0.2),end:UnitPoint(0.5,0.4))), "没有添加临时遮挡")
        live.undo(); live.redo()
        let imported = CaptureDocument(image: sample, style: dusk.style, useStyle: true)
        app.applyPreset(salt, to:imported)
        try require(store.defaultPreset?.id == dark.id && store.captureStyle.windowTitle.isEmpty,
                    "迟到回调、导入图、单图应用或微调覆盖记忆")
        try require(!app.applyPreset(salt, to:first) && store.defaultPreset == dark,
                    "编辑较早的截图改变了下次预设")
        await app.copy(first)
        live = try await next(dark)
        let late = store.stagePreset(salt.id)
        store.update { $0.automaticStyle = false }
        app.applyPreset(dusk,to:live)
        try require(!store.preferences.automaticStyle && store.defaultPreset?.id == dark.id, "关闭美化丢失选择")
        try await next(nil)
        store.update { $0.automaticStyle = true }
        store.commitPreset(late)
        try require(store.defaultPreset == dark, "重新打开开关后接受了旧的回调")
        try await next(dark)
        try await checkPicker(app, directory:directory)
        store.setDefaultPreset(salt.id)
        try await app.acceptMarked(choose(dusk))
        try await next(salt)
        store.followLastPreset()
        live = try await next(dark)
        try await checkPresetLibrary(app, document: live, directory: directory)
        guard let c1 = store.savePreset(name:"样式一",style:dark.style),
              let c2 = store.savePreset(name:"样式二",style:dark.style),
              let same = store.presets.first(where: { $0.id == c1 }),
              let duplicate = store.presets.first(where: { $0.id == c2 }) else { throw Failure("无法建立同款预设") }
        try require(app.applyPreset(same,to:live) && store.defaultPreset == same, "同款第一项未记住")
        try require(app.applyPreset(duplicate,to:live) && store.defaultPreset == duplicate, "同款第二项未记住")
        let archive = try PresetArchive(presets: [duplicate]).encoded()
        let additions = try PresetArchive.imported(archive, existing: store.presets)
        store.update { $0.customPresets.append(contentsOf: additions); $0.customPresets.reverse() }
        store.renamePreset(c2,name:"同款改名")
        store.updatePreset(c2, style:salt.style)
        try require(store.defaultPreset?.id == c2 && store.defaultName == "同款改名" && store.captureStyle == salt.style,
                    "按外观错选了同款预设")
        store.flush()
        let reloaded = AppStore(url: settings)
        guard let current = reloaded.defaultPreset, current.id == c2, current.name == "同款改名",
              current.style == salt.style, reloaded.nextAppearance.presetID == c2 else { throw Failure("同款预设重读后不一致") }
        live = try await next(current, from: reloaded)
        try require(live.selectedPreset(in: store.presets)?.id == c2, "编辑器用外观而非身份标注当前预设")
        store.deletePreset(c2)
        try require(store.defaultPreset?.id == salt.id && store.presets.contains(where: { $0.id == c1 }), "删除未回退至非首项的固定默认")
        app.removeRecent(live)
        guard let older = app.lastDocument else { throw Failure("缺少次新截图") }
        try require(!app.applyPreset(dark, to: older) && store.defaultPreset == salt,
                    "移除最近一张后，编辑旧截图改变了下次样式")
        try await next(salt)
        try await failedAutosave(in: settings.deletingLastPathComponent())
        return ["preset-editor-third-continuous-reload", "preset-selection-success-cancel", "preset-isolation-fixed-follow",
                "preset-id-duplicate-delete", "preset-staged-edit-failure-handoff", "preset-io-warning-retry",
                "preset-library-preview-apply-removed", "preset-all-menu-next-png", "preset-actual-next-png-matrix"]
    }

    /// Exercise SwiftUI's real "全部预设" popup, including its menu-item action.
    /// Only the instance in this isolated process is observed. No system events.
    private static func chooseInEditor(_ preset: StylePreset, using app: AppController) async throws {
        guard let document = app.lastDocument, let current = app.store.defaultPreset else { throw Failure("没有菜单测试截图") }
        let before = app.clipboard.changeCount
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 640),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: EditorView(document: document, store: app.store, app: app)
            .frame(width: 900, height: 640).environment(\.accessibilityEnabled, true))
        window.contentView = host
        window.center(); window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        var found = false
        let observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification,
                                                              object: nil, queue: .main) { notification in
            MainActor.assumeIsolated {
                guard let menu = notification.object as? NSMenu else { return }
                let timer = Timer(timeInterval: 0.16, repeats: false) { _ in
                    MainActor.assumeIsolated {
                        defer { menu.cancelTracking() }
                        guard menu.items.contains(where: { $0.title == current.name + " · 下次截图" }),
                              menu.items.contains(where: { $0.title == "仅本图应用" }),
                              let index = menu.items.firstIndex(where: { $0.title == preset.name && $0.isEnabled })
                        else { return }
                        menu.performActionForItem(at: index)
                        found = true
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try await click(CGPoint(x: 818, y: 510), in: window)
        try await waitFor("全部预设菜单与动作") { found && app.store.defaultPreset == preset && document.style == preset.style }
        try require(document.selectedPresetID == preset.id && app.clipboard.changeCount == before,
                    "菜单切换预设改写了剪贴板或丢失已选身份")
    }

    private static func checkPresetLibrary(_ app: AppController, document: CaptureDocument, directory: URL) async throws {
        let store = app.store, before = app.clipboard.changeCount
        let previous = document.style, dark = StylePreset.builtIns[2], salt = StylePreset.builtIns[3]
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 820, height: 570),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: PresetsView(store: store, app: app, source: document.original,
                                                     document: document).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.center(); window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func applyButton() -> AnyObject? {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            return (host.accessibilityChildren() ?? []).map { $0 as AnyObject }.first {
                $0.accessibilityRole?() == .button && ($0.accessibilityTitle?() == "应用到当前图片" ||
                                                     $0.accessibilityLabel?() == "应用到当前图片")
            }
        }
        try await Task.sleep(for: .milliseconds(280))
        try await click(CGPoint(x: 118, y: 173), in: window)
        try require(document.style == previous && store.defaultPreset == dark && app.clipboard.changeCount == before,
                    "预设库预览修改了当前图片、样式记忆或剪贴板")
        try await waitFor("预设库应用按钮") { applyButton() != nil }
        try require(applyButton()?.accessibilityPerformPress?() == true, "无法从预设库应用样式")
        try await waitFor("预设库应用海盐") { document.style == salt.style && store.defaultPreset == salt }
        try await Task.sleep(for: .milliseconds(240))
        try require(document.selectedPresetID == salt.id && app.clipboard.changeCount == before && store.followsChoices,
                    "预设库应用改写了剪贴板、默认模式或身份")
        try SelectionChecks.snapshot(host, to: directory.appendingPathComponent("follow-library.png"))
        try require(app.applyPreset(dark, to: document) && store.defaultPreset == dark,
                    "预设库应用后不能切回其他样式")
    }

    private static func failedAutosave(in scratch: URL) async throws {
        let blocker = scratch.appendingPathComponent("preference-file")
        let data = Data("fixture".utf8)
        try data.write(to: blocker)
        let file = blocker.appendingPathComponent("settings.json")
        let store = AppStore(url: file)
        let choice = StylePreset.builtIns[2]
        store.commitPreset(store.stagePreset(choice.id))
        try await waitFor("偏好写入失败反馈") { store.saveWarning != nil }
        try require(store.defaultPreset == choice && (try Data(contentsOf: blocker)) == data,
                    "写入错误破坏了已有文件或内存选择")
        try FileManager.default.removeItem(at: blocker)
        store.persist()
        try await waitFor("偏好写入重试") { store.saveWarning == nil }
        try require(AppStore(url: file).defaultPreset == choice, "重试后仍然没有写入正确预设")
        // An older delayed save must not race the synchronous shutdown flush.
        store.setDefaultPreset(StylePreset.builtIns[0].id)
        store.persist()
        store.followLastPreset()
        store.flush()
        try require(AppStore(url: file).defaultPreset == choice, "关闭时被之前的延迟保存覆盖")
    }

    /// verify.sh starts this executable again after the first one exits. No default
    /// fixture is written in this mode, so a broken migration cannot go unnoticed.
    static func relaunch(_ directory: URL) async throws {
        let settings = directory.appendingPathComponent("settings.json")
        let store = AppStore(url: settings)
        let dark = StylePreset.builtIns[2]
        guard let screen = NSScreen.main, store.errorMessage == nil,
              store.followsChoices, store.defaultPreset == dark, !store.preferences.showThumbnail,
              store.preferences.defaultPresetID == StylePreset.builtIns[0].id else {
            throw Failure("重开后没有读取上次选择，或覆盖了固定预设")
        }
        let privateBoard = NSPasteboard.withUniqueName()
        let app = AppController(store: store, clipboard: privateBoard, libraryDirectory: directory.appendingPathComponent("history"),
                                recordingDirectory: directory.appendingPathComponent("media"))
        defer { app.stop(); privateBoard.releaseGlobally() }
        let image = SampleImage.make(width: 700, height: 438)
        let frame = try FrozenFrame(image: image, pointSize: CGSize(width: image.width, height: image.height))
        let next = ScreenSelection(displayID: 0, rectangle: CGRect(origin: .zero, size: frame.pointSize), scale: 1, screen: screen,
                                   appearance: store.nextAppearance, frozenFrame: frame)
        try await app.acceptMarked(next)
        guard let png = privateBoard.data(forType: .png) else { throw Failure("重开后未复制 PNG") }
        let output = try StyleCompositor.decode(png)
        try require(output.width == 892 && output.height == 670 &&
                    png == (try StyleCompositor.encode(try StyleCompositor.render(image, style: dark.style))),
                    "重开后输出未保留深色顶栏")
        try png.write(to: directory.appendingPathComponent("follow-relaunch.png"))
        try JSONSerialization.data(withJSONObject: ["result": "passed", "preset": dark.id, "generalClipboardModified": false,
            "screenCaptureAttempted": false, "pixels": [output.width, output.height]], options: [.prettyPrinted, .sortedKeys])
            .write(to: directory.appendingPathComponent("relaunch.json"))
    }

    private static func checkPicker(_ app:AppController, directory:URL) async throws {
        let store = app.store
        let menu = NSHostingView(rootView: MenuView(store:store,app:app))
        let window = NSWindow(contentRect:.init(x:0,y:0,width:324,height:590),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed = false; window.contentView = menu; window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for:.milliseconds(160))
        func find(_ view:NSView) -> CapturePopup? {
            if let picker = view as? CapturePopup, picker.accessibilityLabel() == "截图默认预设" { return picker }
            for child in view.subviews { if let picker = find(child) { return picker } }
            return nil
        }
        guard let picker = find(menu), let index = picker.itemTitles.firstIndex(of:"海盐"),
              let live = app.lastDocument else { throw Failure("原生预设菜单缺失") }
        picker.selectItem(at:index); picker.sendAction(picker.action, to:picker.target)
        app.applyPreset(StylePreset.builtIns[0], to:live)
        try require(!store.preferences.followsPresets && store.defaultName == "海盐", "固定模式被本图选择覆盖")
        picker.selectItem(at:0); picker.sendAction(picker.action, to:picker.target)
        try require(store.preferences.followsPresets && store.defaultName == "深色窗口", "切回沿用未找回选择")
        try await DeveloperChecks.snapshot(MenuView(store:store,app:app),name:"follow-menu.png",
                                           width:324,height:590,appearance:.light,directory:directory)
    }
}

extension AfterFlowChecks {
    private static func copyVariants(_ app:AppController, scratch:URL, directory:URL) async throws -> [String] {
        let board = app.clipboard
        let input = SampleImage.make(width:700,height:438)
        let doc = CaptureDocument(image:input,style:StylePreset.builtIns[2].style,useStyle:true)
        let before = app.store.preferences
        await app.copy(doc)
        let old = board.data(forType:.png)
        let mask = Annotation(kind:.redact,start:UnitPoint(0.1,0.29),end:UnitPoint(0.64,0.49))
        try require(doc.addAnnotation(mask) && doc.masksChanged && doc.copyState(on:board) == .modified &&
                    doc.copyNotice(for:doc.copyState(on:board))?.contains("遮挡已改") == true &&
                    old != nil && board.data(forType:.png) == old && doc.message == nil, "遮挡后仍显示旧复制状态或误写剪贴板")
        try await DeveloperChecks.snapshot(EditorView(document:doc,store:app.store,app:app),name:"delivery-mask.png",
            width:900,height:640,appearance:.light,directory:directory)
        doc.showsCopyNotice = false
        doc.undo()
        try require(doc.showsCopyNotice && doc.masksChanged, "撤销遮挡没有重新提示")
        doc.redo()
        board.clearContents(); board.setString("isolated", forType:.string)
        try require(doc.copyState(on:board) == .replaced, "外部替换后仍声称剪贴板是上版")
        doc.addAnnotation(Annotation(kind:.arrow,start:UnitPoint(0.8,0.7),end:UnitPoint(0.4,0.45)))
        var crop = doc.edits
        crop.crop = UnitRect(x: 0.1, y: 0.125, width: 0.8, height: 0.75)
        crop.annotations.append(Annotation(kind: .text, start: UnitPoint(0.115,0.15), end: UnitPoint(0.3,0.23), text: "A · 01"))
        crop.annotations.append(Annotation(kind: .watermark, start: UnitPoint(0.63,0.77), end: UnitPoint(0.87,0.86), text: "DEMO"))
        try require(doc.setEdits(crop), "裁剪、文字或水印未生效")
        doc.rotate()
        let edited = doc.edits
        doc.showOriginal = true
        let plain = CaptureDocument(image:input,style:doc.style,useStyle:false,edits:doc.edits)
        for scale in [0.5,1,2,3] {
            doc.outputScale = scale; plain.outputScale = scale
            let revision = doc.outputRevision
            let expected = try await plain.rendered()
            await app.copy(doc,variant:.plain)
            guard let data = board.data(forType:.png) else { throw Failure("无美化复制缺少 PNG") }
            let actual = try StyleCompositor.decode(data)
            let pixel = NSBitmapImageRep(cgImage: actual).colorAt(x: Int(205 * scale), y: Int(280 * scale))?.usingColorSpace(.sRGB)
            try require((pixel?.alphaComponent ?? 0) == 1 && (pixel?.redComponent ?? 1) < 0.2,
                        "无美化版遮挡没有覆盖目标像素")
            try require(data == (try StyleCompositor.encode(expected)) && actual.width == Int(330 * scale)
                        && actual.height == Int(560 * scale) && doc.outputRevision == revision && doc.useStyle
                        && doc.copyState(on:board) == .plain && doc.copiedImage == nil && !doc.masksChanged,
                        "无美化复制丢失标注或改变倍率、成品缓存与文档")
            if scale == 0.5 {
                try await DeveloperChecks.snapshot(ThumbnailView(document:doc,app:app,onHover:{_ in},onClose:{}),
                    name:"delivery-plain.png",width:326,height:270,appearance:.dark,directory:directory)
                try await DeveloperChecks.snapshot(EditorView(document:doc,store:app.store,app:app),
                    name:"delivery-plain-editor.png",width:900,height:640,appearance:.dark,directory:directory)
            }
            let next = try await app.prepareExport(doc)
            let raw = try await app.prepareExport(doc, originalOnly: true)
            let rawImage = try StyleCompositor.decode(raw.data)
            let styled = try StyleCompositor.decode(next.data)
            let current = try await doc.rendered()
            try require(raw.data == (try StyleCompositor.encode(input)) && rawImage.width == 700 && rawImage.height == 438 &&
                        next.data == (try StyleCompositor.encode(current)) && next.data != data &&
                        styled.width == Int(522 * scale) && styled.height == Int(792 * scale),
                        "无美化复制影响后续保存，或原始截图受倍率影响")
            if scale == 1 {
                try data.write(to: directory.appendingPathComponent("delivery-plain-pixels.png"))
                try next.data.write(to: directory.appendingPathComponent("delivery-styled-pixels.png"))
                try raw.data.write(to: directory.appendingPathComponent("delivery-original-pixels.png"))
                try await verifyDragAndShare(doc, expected: next.data)
            }
            await app.copy(doc)
            try require(board.data(forType:.png) == next.data && doc.copyState(on:board) == .current &&
                        doc.edits == edited && doc.outputRevision == revision, "普通复制继承了无美化版，或污染文档")
        }
        doc.undo()
        try require(doc.edits == crop && doc.canRedo, "一次性输出进入了撤销栈")
        doc.redo()
        try require(doc.edits == edited, "重做后丢失文字、水印或遮挡")
        doc.outputScale = 1
        let count = board.changeCount
        try await app.copyAndSave(doc, destination:{ _ in nil })
        try require(board.changeCount == count && !app.copying && !app.saving, "取消组合输出改写剪贴板或状态未释放")
        do {
            try await app.copyAndSave(doc,destination:{ _ in scratch })
            throw Failure("目录被当作文件写入")
        } catch let error as Failure { throw error }
          catch { try require(board.changeCount == count && doc.saveError != nil, "写入失败却先写了剪贴板或没有提示") }
        await app.copy(doc)
        try require(doc.saveError != nil, "复制成品吞掉了仍未解决的保存错误")
        let out = scratch.appendingPathComponent("combined.png")
        try await app.copyAndSave(doc,destination:{ _ in out })
        let saved = try Data(contentsOf: out)
        let combined = try StyleCompositor.encode(try await doc.rendered())
        try require(board.data(forType:.png) == saved && doc.copyState(on:board) == .current &&
                    saved == combined && app.store.preferences == before && doc.saveError == nil,
                    "组合输出文件与剪贴板不一致或改写设置")
        try await verifyPartialSave(app, document: doc, scratch: scratch, expected: combined)
        await app.copy(doc)
        let amended = board.changeCount
        let late = Task { await app.copy(doc,variant:.plain) }
        for _ in 0..<10 where !app.copying { await Task.yield() }
        try require(app.copying, "未进入异步复制")
        doc.flip()
        await late.value
        try require(board.changeCount == amended && !doc.masksChanged && doc.copyState(on:board) == .modified,
                    "旧渲染覆盖新编辑")
        let stale = try await app.prepareExport(doc)
        doc.flip()
        do {
            try await app.writeExport(stale, to: out, document: doc)
            throw Failure("选文件时编辑图片却保存了旧版本")
        } catch let error as Failure { throw error }
          catch { try require(try Data(contentsOf: out) == saved, "过时保存替换了现有文件") }
        doc.outputScale = 4
        do {
            try await app.copyAndSave(doc, destination: { _ in out })
            throw Failure("无法渲染的倍率仍然复制了原图")
        } catch CaptureFailure.imageTooLarge {
            try require(try Data(contentsOf: out) == saved && board.changeCount == amended, "渲染失败却改写了文件或剪贴板")
        }
        return ["delivery-mask-status", "delivery-plain-and-styled-scales", "delivery-copy-save-failure-cancel",
                "delivery-stale-revision", "delivery-drag-share-and-raw", "delivery-partial-and-retry"]
    }

    private static func verifyDragAndShare(_ doc: CaptureDocument, expected: Data) async throws {
        let provider = doc.itemProvider()
        defer { withExtendedLifetime(provider) {} }
        let dragged: Data = try await withCheckedThrowingContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.png.identifier) { data, error in
                if let data { continuation.resume(returning: data) }
                else { continuation.resume(throwing: error ?? Failure("拖出缺少成品")) }
            }
        }
        let image = try await ShareImageButton.Coordinator(document: doc).preparedImage()
        guard let shared = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { throw Failure("分享成品缺少像素") }
        try require(dragged == expected && (try StyleCompositor.encode(shared)) == expected,
                    "拖出或系统分享准备的图片没有保留当前成品")
    }

    private static func verifyPartialSave(_ app: AppController, document: CaptureDocument, scratch: URL, expected: Data) async throws {
        let destination = scratch.appendingPathComponent("parallel.png")
        let board = app.clipboard
        let pending = Task { try await app.copyAndSave(document, destination: { _ in destination }) }
        for _ in 0..<100 where !app.copying { await Task.yield() }
        try require(app.copying && app.saving, "未进入组合输出")
        board.clearContents(); board.setString("newer", forType: .string)
        do {
            try await pending.value
            throw Failure("旧输出覆盖了更新的剪贴板")
        } catch let error as Failure { throw error }
          catch {
            try require(try Data(contentsOf: destination) == expected && board.string(forType: .string) == "newer"
                        && error.localizedDescription.hasPrefix("文件已保存") && !app.copying && !app.saving,
                        "文件部分成功状态不正确或吞掉了新剪贴板")
        }
        await app.copy(document)
        try require(board.data(forType: .png) == expected && (try Data(contentsOf: destination)) == expected,
                    "未能单独重试复制")
    }
}

extension AfterFlowChecks {
    private static func pan(directory:URL, board:NSPasteboard) throws -> [String] {
        let bounds = CGRect(x:0,y:0,width:880,height:550)
        let view = SelectionView(frame:bounds)
        view.frozenFrame = try FrozenFrame(image:SampleImage.make(width:1760,height:1100),pointSize:bounds.size)
        view.scale = 2; view.allowsMarkup = true; view.colorBoard = board
        view.configureStyles(presets:[],appearance:SelectionAppearance(style:CaptureStyle(),enabled:false,name:"普通"),confirmTitle:"复制")
        let panel = SelectionPanel(contentRect:bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false; panel.contentView = view; panel.center()
        panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view)
        defer { panel.close() }
        var finished: [CGRect?] = []
        view.onFinish = { finished.append($0) }
        func mouse(_ type:NSEvent.EventType,_ x:CGFloat,_ y:CGFloat,_ flags:NSEvent.ModifierFlags = []) {
            let event = NSEvent.mouseEvent(with:type,location:view.convert(CGPoint(x:x,y:y),to:nil),modifierFlags:flags,
                timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            panel.sendEvent(event)
        }
        func space(_ type:NSEvent.EventType) {
            panel.sendEvent(NSEvent.keyEvent(with:type,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                windowNumber:panel.windowNumber,context:nil,characters:" ",charactersIgnoringModifiers:" ",isARepeat:false,keyCode:49)!)
        }
        mouse(.leftMouseDown,100,100); mouse(.leftMouseDragged,460,335)
        space(.keyDown); mouse(.leftMouseDragged,490,315)
        try require(view.rectangle == CGRect(x:130,y:80,width:360,height:235), "空格没有保持原尺寸平移")
        try SelectionChecks.snapshot(view,to:directory.appendingPathComponent("selection-hold-space.png"))
        space(.keyUp); mouse(.leftMouseDragged,540,352)
        space(.keyDown); mouse(.leftMouseDragged,570,372); mouse(.leftMouseUp,570,372)
        space(.keyUp)
        try require(finished.count == 1 && finished[0] == CGRect(x:160,y:100,width:410,height:272), "连续续拉或先松鼠标误重选")
        view.resetSelection()
        mouse(.leftMouseDown,620,315); mouse(.leftMouseDragged,330,115)
        space(.keyDown); mouse(.leftMouseDragged,305,88); space(.keyUp)
        mouse(.leftMouseUp,305,88,.option)
        try require(view.ready && view.rectangle == CGRect(x:305,y:88,width:290,height:200) && finished.count == 1,"反向平移后 ⌥ 未进入调整")
        space(.keyDown); space(.keyUp)
        try require(!view.ready && view.rectangle.isEmpty,"锁定后空格重选失效")
        view.resetSelection()
        mouse(.leftMouseDown,200,160); mouse(.leftMouseDragged,370,310); space(.keyDown)
        view.cancelOperation(nil)
        mouse(.leftMouseUp,370,310); space(.keyUp)
        try require(finished.count == 2 && finished[1] == nil,"平移中 Esc 后仍交付")
        view.resetSelection()
        mouse(.leftMouseDown,100,90); mouse(.leftMouseDragged,300,215); space(.keyDown)
        panel.resignKey(); mouse(.leftMouseUp,300,215)
        try require(finished.count == 2 && view.rectangle.isEmpty, "平移中失焦后仍交付")
        return ["selection-pan-hold-resume", "selection-pan-release-order", "selection-pan-cancel-focus"]
    }
}
