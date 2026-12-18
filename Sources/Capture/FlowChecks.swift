import AppKit
import CaptureCore

@MainActor
enum FlowChecks {
    static func require(_ ok: Bool, _ message: String) throws {
        guard ok else { throw DeveloperChecks.CheckFailure(message) }
    }
    private static func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw DeveloperChecks.CheckFailure("等待超时：" + label)
    }
    static func precision(directory: URL, board: NSPasteboard) throws -> [String] {
        let image = SampleImage.make(width:1760,height:1100)
        let bounds = CGRect(x:0,y:0,width:880,height:550)
        let frame = try FrozenFrame(image:image,pointSize:bounds.size)
        let view = SelectionView(frame:bounds)
        view.scale = 2; view.frozenFrame = frame; view.colorBoard = board; view.adjustable = true; view.allowsMarkup = true
        view.configureStyles(presets:[], appearance:SelectionAppearance(style:CaptureStyle(), enabled:false,name:"普通"),confirmTitle:"复制")
        let panel = SelectionPanel(contentRect:bounds,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed = false; panel.contentView = view
        panel.center(); panel.makeKeyAndOrderFront(nil); panel.makeFirstResponder(view)
        defer { panel.close() }
        let initial = CGRect(x:100,y:89,width:551,height:281)
        view.restoreRecordingSelection(initial,windowID:nil)
        func mouse(_ type:NSEvent.EventType,_ p:CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with:type,location:view.convert(p,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
        }
        func key(_ code: UInt16,_ flags: NSEvent.ModifierFlags = []) {
            view.keyDown(with:NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:flags,timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!)
        }
        func drag(_ start: CGPoint, _ end: CGPoint) {
            panel.sendEvent(mouse(.leftMouseDown,start)); panel.sendEvent(mouse(.leftMouseDragged,end)); panel.sendEvent(mouse(.leftMouseUp,end))
            view.layoutSubtreeIfNeeded()
        }
        view.layoutSubtreeIfNeeded()
        let grip = view.toolbar.grip
        let start = grip.convert(CGPoint(x:grip.bounds.midX,y:grip.bounds.midY),to:view)
        let before = view.toolbar.frame
        drag(start,CGPoint(x:119,y:42))
        try require(view.toolbar.frame != before && view.bounds.contains(view.toolbar.frame) && view.rectangle == initial && view.ink.past.isEmpty, "移动工具栏误改选区或撤销栈")
        let copyX = view.toolbar.confirm.frame.minX
        view.selectTool(.arrow)
        view.layoutSubtreeIfNeeded()
        try require(view.toolbar.confirm.frame.minX == copyX && !view.quickBar.frame.intersects(view.toolbar.frame) && view.bounds.contains(view.quickBar.frame),"浮条移动后属性脱离或遮挡了复制")
        try SelectionChecks.snapshot(view,to:directory.appendingPathComponent("selection-moved-toolbar.png"))
        view.selectTool(.move)
        view.resetToolbarPosition()
        view.editSize()
        guard let editor = view.sizePanel else { throw DeveloperChecks.CheckFailure("尺寸面板未显示") }
        editor.w.stringValue = "90000"; editor.apply.performClick(nil)
        try require(view.sizePanel != nil && view.rectangle == initial, "超出屏幕后仍应用")
        editor.ratio.selectedSegment = 3; editor.w.stringValue = "1200"
        _ = editor.ratio.sendAction(editor.ratio.action,to:editor.ratio.target)
        try require(editor.h.stringValue == "675","比例没有联动")
        try SelectionChecks.snapshot(view,to:directory.appendingPathComponent("selection-pixels.png"))
        editor.dismiss()
        try require(view.rectangle == initial && view.sizePanel == nil && view.ink.past.isEmpty,"取消精调产生副作用")
        view.editSize()
        view.sizePanel?.w.stringValue = "1201"; view.sizePanel?.h.stringValue = "601"
        view.sizePanel?.repeatSize.state = .on
        view.sizePanel?.submit()
        key(124,.option)
        let crop = try frame.cropped(to:view.rectangle)
        try require(crop.width == 1201 && crop.height == 601 && view.rectangle.minX == initial.minX+0.5, "物理像素微调或奇数尺寸错误")
        let point = CGPoint(x:450,y:260)
        key(6); view.mouseMoved(with:mouse(.mouseMoved,point))
        guard let color = view.lens.hex, !view.lens.isHidden else { throw DeveloperChecks.CheckFailure("取色镜未显示") }
        key(8)
        try require(board.string(forType:.string) == color && color.count == 7, "C 键没有复制色值")
        try SelectionChecks.snapshot(view,to:directory.appendingPathComponent("selection-loupe.png"))
        view.ink.before = view.inkState
        view.ink.marks = [Annotation(kind:.redact,start:UnitPoint(0.48,0.43),end:UnitPoint(0.6,0.55))]
        view.recordInkStep()
        view.mouseMoved(with:mouse(.mouseMoved,point))
        let count = board.changeCount
        key(8)
        try require(view.lens.hex == nil && board.changeCount == count, "遮挡区域旁仍能读取像素")
        view.travelInk(redo:false)
        key(6); view.mouseMoved(with:mouse(.mouseMoved,point))
        try require(view.lens.hex != nil && !view.lens.isHidden, "撤销遮挡后无法取色")
        view.travelInk(redo:true)
        key(8)
        try require(view.lens.isHidden && board.changeCount == count, "重做遮挡后仍能复制缓存的原色")
        view.hideLens()
        var transferred = false
        view.onFinish = { _ in transferred = true }
        view.recordGIF()
        try require(!transferred && view.outputError?.contains("原画") == true, "遮挡转实时录制未阻止")
        view.ink.marks = []; view.redrawSelection()
        drag(CGPoint(x:719,y:422),CGPoint(x:864,y:499))
        let repeated = try frame.cropped(to:view.rectangle)
        try require(repeated.width == 1201 && repeated.height == 601 && bounds.contains(view.rectangle), "重复截图靠边时改变了固定尺寸")
        let target = CaptureWindow(id: 7101, title: "示例", frame: initial)
        view.windows = [target]
        view.restoreRecordingSelection(initial, windowID: target.id)
        var locked: CGWindowID?
        view.onWindow = { if view.intent == .scroll { locked = $0.id } }
        view.stageScroll()
        view.confirmSelection()
        try require(locked == target.id && !transferred, "长图交接时丢失已锁窗口身份")
        view.cancelOperation(nil); view.resetSelection()
        view.setFrameSize(CGSize(width:355,height:420))
        view.restoreRecordingSelection(CGRect(x:10,y:20,width:330,height:360),windowID:nil)
        view.layoutSubtreeIfNeeded()
        try require(SelectionHandle.allCases.allSatisfy {
            !view.toolbar.frame.insetBy(dx:-7,dy:-7).contains($0.point(in:view.rectangle))
        }, "自动工具条遮挡选区角点")
        try SelectionChecks.snapshot(view,to:directory.appendingPathComponent("selection-corners.png"))
        return ["flow-window-scroll-identity","flow-grip-and-properties","flow-size-and-repeat","flow-loupe-and-shield","flow-handoff-protect-marks"]
    }

    private static func contactSheet() -> CGImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:960,pixelsHigh:600,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        NSColor.white.setFill()
        CGRect(x:0,y:0,width:960,height:600).fill()
        for i in 0..<16 {
            let y = 558.0-Double(i)*34.8
            ("sample-\(i)@example.invalid" as NSString).draw(at:CGPoint(x:123,y:y),withAttributes:[
                .font:NSFont.monospacedSystemFont(ofSize:17, weight:.regular), .foregroundColor:NSColor.black])
            ("Draft   /   Section \(i+1)" as NSString).draw(at:CGPoint(x:590,y:y),withAttributes:[
                .font:NSFont.systemFont(ofSize:17),.foregroundColor:NSColor.darkGray])
        }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage!
    }

    static func verifyVision() async throws {
        let image = contactSheet()
        let detected = try await Task.detached { try TextRecognition.recognize(image).lines.filter(\.isSensitive) }.value
        try require(!detected.isEmpty && detected.contains { $0.text.contains("@") && $0.bounds.x < 0.5 },
                    "Vision 未在自有测试图的正确列检测到邮箱")
    }
    static func privacy(directory: URL) async throws -> [String] {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = directory.appendingPathComponent("review-fixture.json")
        var settings = AppPreferences()
        settings.showThumbnail = false
        var options = CaptureOptions()
        options.reviewPrivacy = true; settings.captureOptions = options
        try PreferencesIO.save(settings,to:url)
        let app = AppController(store:AppStore(url:url), clipboard:board, libraryDirectory:directory.appendingPathComponent("review-library"), recordingDirectory:directory.appendingPathComponent("review-recordings"))
        defer { app.stop() }
        var history = HistoryOptions(); history.enabled = true
        app.library.configure(history)
        guard let screen = NSScreen.main else { throw DeveloperChecks.CheckFailure("找不到自检屏幕") }
        let image = contactSheet()
        let frame = try FrozenFrame(image:image,pointSize:CGSize(width:480,height:300))
        let rect = CGRect(origin:.zero,size:frame.pointSize)
        let request = ScreenSelection(displayID:0,rectangle:rect,scale:2,screen:screen,
                                   appearance:.init(style:CaptureStyle(),enabled:false,name:"普通"),frozenFrame:frame)
        try require(!request.hasOriginalDisplay([],originalFrame:screen.frame) &&
                    !request.hasOriginalDisplay([screen],originalFrame:screen.frame.offsetBy(dx:1,dy:0)),
                    "失屏或显示器布局改变后允许恢复")
        let review = app.privacyReview
        let lines = (0..<16).map { i in
            RecognizedLine(text:"sample-\(i)@example.invalid", bounds:UnitRect(x:0.12,y:0.04+Double(i)*0.058,width:0.34,height:0.03))
        }
        try require(lines.allSatisfy(\.isSensitive) && !RecognizedLine(text:"星期三",bounds:UnitRect()).isSensitive, "合成敏感行分类不正确")
        let count = board.changeCount
        func untouched() throws {
            try require(board.changeCount == count && app.recentDocuments.isEmpty && app.library.entries.isEmpty && app.lastDocument == nil,
                        "隐私确认前自动交付或写入历史")
        }
        func snapshot(_ name:String,_ dark:Bool = false) async throws {
            guard let window = review.window, let host = window.contentView else { throw DeveloperChecks.CheckFailure("隐私窗口已提前关闭") }
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            window.setContentSize(window.contentMinSize)
            try await Task.sleep(for:.milliseconds(160))
            host.layoutSubtreeIfNeeded()
            try require(host.bounds.width >= 680 && host.bounds.height >= 400, "扫描中的小视图覆盖了最小窗口尺寸：\(host.bounds.size)，下限 \(window.contentMinSize)")
            try SelectionChecks.snapshot(host,to:directory.appendingPathComponent(name+".png"))
        }
        review.scanner = { _ in throw CaptureFailure.invalidImage }
        let canceled = Task { try await app.acceptMarked(request) }
        try await wait("扫描错误") { review.stage == .failed }
        try untouched()
        try await snapshot("privacy-error")
        review.accept()
        try require(review.window != nil, "错误状态仍提交原图")
        review.scanner = { _ in [] }
        review.scan()
        try await wait("空候选") { review.stage == .choosing }
        try await snapshot("privacy-empty")
        review.cancel()
        do { try await canceled.value; throw DeveloperChecks.CheckFailure("取消交付仍成功") } catch is CancellationError { }
        try untouched()
        review.scanner = { _ in Thread.sleep(forTimeInterval:0.23); return [] }
        let late = Task { try await app.acceptMarked(request) }
        try await wait("启动过期回调") { review.window != nil }
        late.cancel()
        do { try await late.value; throw DeveloperChecks.CheckFailure("旧请求未取消") } catch is CancellationError {}
        try untouched()
        var soft = ImageEdits()
        soft.annotations = [Annotation(kind:.pixelate,start:UnitPoint(0.1,0),end:UnitPoint(0.5,0.38))]
        let editDoc = CaptureDocument(image:image,style:CaptureStyle(),useStyle:false,edits:soft)
        review.scanner = { input in
            guard let red = NSBitmapImageRep(cgImage:input).colorAt(x:118,y:34)?.usingColorSpace(.sRGB)?.redComponent,
                  red < 0.25 else { throw CaptureFailure.invalidImage }
            return []
        }
        let verify = Task { try await review.run(editDoc,on:screen) }
        try await wait("含像素化的审核图") { review.stage == .choosing && review.hasSoftMasks }
        let before = review.preview?.cgImage(forProposedRect:nil,context:nil,hints:nil)
        review.strengthen = true
        guard let before, let after = review.preview?.cgImage(forProposedRect:nil,context:nil,hints:nil) else {
            throw DeveloperChecks.CheckFailure("审核预览未切换")
        }
        try require(!darkPixel(before) && darkPixel(after), "审核预览没有区分像素化和实心遮挡")
        try await snapshot("privacy-strengthen")
        review.accept()
        let approved = try await verify.value
        try require(approved.annotations.first?.kind == .redact && editDoc.edits == soft, "加强遮挡未应用或覆盖原文档")
        try untouched()
        review.scanner = { _ in lines }
        let submitted = Task { try await app.acceptMarked(request) }
        try await wait("候选列表") { review.stage == .choosing && review.lines.count == lines.count }
        review.toggle(lines[0]); review.accept()
        try await snapshot("privacy-omissions",true)
        try require(review.stage == .confirmOmissions, "忽略没有二次确认")
        try untouched()
        review.revise(); review.toggle(lines[0])
        try await snapshot("privacy-review")
        try require(review.lines.count == 16 && review.marked.count == 16, "旧扫描覆盖新文档")
        review.accept()
        try await submitted.value
        guard let doc = app.lastDocument, let png = board.data(forType:.png) else { throw DeveloperChecks.CheckFailure("批准后没有复制") }
        try require(doc.edits.annotations.count == 16 && doc.privacyReviewed, "待交付内容未遮挡")
        doc.undo()
        app.library.schedule(doc)
        await app.library.flush()
        let recovered = try await app.library.read(doc.id)
        let shared = try StyleCompositor.decode(png)
        let stored = try recovered.image()
        func darkPixel(_ image: CGImage) -> Bool {
            let rep = NSBitmapImageRep(cgImage:image)
            return (rep.colorAt(x:118,y:34)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.25
        }
        try require(!darkPixel(image) && darkPixel(shared) && darkPixel(stored) && recovered.edits.annotations.isEmpty, "原图或自动历史泄露，或撤销污染安全快照")
        return ["flow-privacy-soft-mask-preview","flow-privacy-before-copy","flow-privacy-cancel-error-empty","flow-privacy-late-and-confirm","flow-privacy-history-sealed"]
    }

    static func handoff(directory: URL, app: AppController) async throws -> [String] {
        let rec = app.recording
        let sample = try await QuickRecordingChecks.prepareSample(rec)
        defer { sample.close(); app.cancelCapture(); app.selectionContext = nil; rec.selectionContext = nil }
        guard let originalContext = rec.selectionContext else { throw DeveloperChecks.CheckFailure("缺少示例屏幕") }
        var freezes = 0
        let routes = try await AfterFlowChecks.presetRoutes(originalContext(), directory: directory)
        app.selectionContext = { freezes += 1; return try await originalContext() }
        let previous = rec.options
        defer { rec.options = previous }
        rec.options.scope = .display; rec.options.countdown = 0; rec.options.microphone = false
        rec.options.adjustBeforeRecording = false
        let originalOptions = rec.options
        app.beginCapture()
        try await wait("截图选区") { NSApp.keyWindow?.contentView is SelectionView }
        guard let first = NSApp.keyWindow?.contentView as? SelectionView else { throw DeveloperChecks.CheckFailure("缺少截图窗口") }
        let region = CGRect(x:125,y:123,width:451,height:283)
        let appearance = SelectionAppearance(style:CaptureStyle(),enabled:false,name:"用于回退")
        first.setAppearance(appearance)
        first.restoreRecordingSelection(region,windowID:nil)
        first.recordGIF()
        try await wait("录制等待确认") { rec.phase == .selecting && rec.quickReady && !app.busy }
        try require(rec.options.isGIF && rec.effectiveAdjustment && rec.options.scope == .area,"转 GIF 没有强制区域确认")
        rec.cancelPreparation()
        try await wait("恢复原截图") { app.busy && (NSApp.keyWindow?.contentView as? SelectionView)?.ready == true }
        guard let restored = NSApp.keyWindow?.contentView as? SelectionView else { throw DeveloperChecks.CheckFailure("缺少恢复视图") }
        try require(restored.rectangle == region && restored.outputAppearance == appearance && restored.frozenFrame?.image === first.frozenFrame?.image && freezes == 1 &&
                    rec.options == originalOptions, "回退时丢失原框、样式、冻结图或污染偏好")
        try SelectionChecks.snapshot(restored,to:directory.appendingPathComponent("selection-record-return.png"))
        return routes + ["flow-handoff-frozen-return"]
    }
}
