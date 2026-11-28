import AppKit
import CaptureCore

/// Drives the real selection view with local events over a generated sample only.
@MainActor
enum SelectionChecks {
    static func run(store: AppStore, directory: URL) async throws -> [String] {
        let before = store.preferences
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 940, height: 660))
        let sample = SampleImage.make(width: 1440, height: 900)
        let image = NSImageView(frame: root.bounds)
        image.image = NSImage(cgImage: sample, size: CGSize(width: 1440, height: 900)); image.imageScaling = .scaleAxesIndependently
        root.addSubview(image)
        let view = SelectionView(frame: root.bounds); view.scale = 2; view.adjustable = true
        var customStyle = CaptureStyle(); customStyle.windowFrame = true; customStyle.windowAppearance = .dark
        let custom = StylePreset(name: "工作分享 · 测试", style: customStyle)
        let presets = StylePreset.builtIns + [custom]
        let initial = SelectionAppearance(style: store.captureStyle, enabled: store.preferences.automaticStyle, name: store.defaultName)
        view.configureStyles(presets: presets, appearance: initial, confirmTitle: "截图并复制")
        root.addSubview(view)
        let window = SelectionPanel(contentRect: root.bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Capture · 选区交互测试"; window.isReleasedWhenClosed = false; window.contentView = root
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        window.makeFirstResponder(view)
        defer { window.close() }
        try await Task.sleep(nanoseconds: 120_000_000)
        var finished: [CGRect?] = [], chosen: [CGWindowID] = []
        view.onFinish = { finished.append($0) }
        view.onWindow = { chosen.append($0.id) }

        func event(_ type: NSEvent.EventType, _ point: CGPoint, flags:NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func drag(_ start: CGPoint, _ end: CGPoint) {
            view.mouseDown(with: event(.leftMouseDown, start)); view.mouseDragged(with: event(.leftMouseDragged, end)); view.mouseUp(with: event(.leftMouseUp, end))
        }
        func key(_ code: UInt16, shift: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
            window.makeFirstResponder(view); window.sendEvent(event)
        }
        drag(CGPoint(x: 110, y: 140), CGPoint(x: 620, y: 420))
        try require(view.ready && !view.toolbar.isHidden && finished.isEmpty, "调整模式松手后没有保留选区或提前触发截图")
        drag(CGPoint(x: 300, y: 260), CGPoint(x: 340, y: 280))
        try require(view.rectangle == CGRect(x: 150, y: 160, width: 510, height: 280) && finished.isEmpty, "移动选区改变了尺寸或提前截图")
        drag(CGPoint(x: 660, y: 440), CGPoint(x: 710, y: 480))
        try require(view.rectangle == CGRect(x: 150, y: 160, width: 560, height: 320), "选区控制点未正确调整范围")
        key(124); key(125, shift: true)
        try require(view.rectangle.origin == CGPoint(x: 151, y: 170), "方向键或 Shift 加速微调没有正确移动选区")
        let selected = view.rectangle
        guard let menu = view.toolbar.styles.menu,
              let customIndex = menu.items.firstIndex(where: { $0.tag == presets.count - 1 && $0.action != nil }),
              let plainIndex = menu.items.firstIndex(where: { $0.tag == -1 && $0.action != nil }) else { throw DeveloperChecks.CheckFailure("选区样式菜单缺少自定义或普通截图") }
        menu.performActionForItem(at: customIndex)
        try require(view.outputAppearance == SelectionAppearance(style: customStyle, enabled: true, name: custom.name), "选区菜单未应用自定义样式")
        menu.performActionForItem(at: plainIndex)
        try require(view.outputAppearance?.enabled == false && view.rectangle == selected && finished.isEmpty, "普通截图切换改变了范围或提前截图")
        menu.performActionForItem(at: customIndex)
        try require(store.preferences == before && view.toolbar.styles.title.contains(custom.name), "本次样式修改了截图默认或未显示选中样式")
        var opened = false, closed = false
        view.onMenuTracking = { tracking in if tracking { opened = true } else { closed = true } }
        let dismissMenu = Timer(timeInterval: 0.35, repeats: false) { _ in MainActor.assumeIsolated { menu.cancelTracking() } }
        RunLoop.main.add(dismissMenu, forMode: .common)
        view.toolbar.styles.performClick(nil)
        dismissMenu.invalidate()
        try require(opened && closed && view.ready && finished.isEmpty && window.firstResponder === view, "样式菜单不能正常关闭并将焦点交回待确认选区")
        root.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        try await Task.sleep(nanoseconds: 100_000_000)
        try snapshot(root, to: directory.appendingPathComponent("selection-adjustment.png"))
        key(36)
        try require(finished.count == 1 && finished[0] == selected && chosen.isEmpty, "回车没有仅确认一次调整后的范围")

        // The toolbar uses actual native button targets, not test-only closures.
        view.toolbar.redraw.performClick(nil)
        try require(!view.ready && view.rectangle.isEmpty && view.outputAppearance?.name == custom.name && finished.count == 1, "重新框选没有清空范围并保留本次样式")
        key(36)
        try require(finished.count == 1, "空选区按回车仍然确认")
        drag(CGPoint(x: 930, y: 650), CGPoint(x: 650, y: 490))
        try require(view.bounds.contains(view.toolbar.frame), "靠近屏幕边缘时浮动工具条超出显示范围")
        view.toolbar.confirm.performClick(nil)
        try require(finished.count == 2 && finished[1] == view.rectangle, "工具条确认按钮没有使用当前选区")
        key(53)
        try require(finished.count == 3 && finished[2] == nil, "Esc 没有取消选区")
        finished.removeAll(); view.resetSelection()
        drag(CGPoint(x: 300, y: 300), CGPoint(x: 300, y: 300))
        try require(!view.ready && finished.isEmpty, "无效小选区退出了调整模式或触发截图")
        view.adjustable = false
        drag(CGPoint(x: 120, y: 160), CGPoint(x: 430, y: 390))
        try require(finished.count == 1 && finished[0] == CGRect(x: 120, y: 160, width: 310, height: 230), "松手即截模式发生回归")

        finished.removeAll(); view.resetSelection(); view.adjustable = true; view.windowMode = true
        let sampleWindow = CaptureWindow(id: 1234, title: "测试窗口", frame: CGRect(x: 210, y: 180, width: 370, height: 260))
        view.windows = [sampleWindow]
        let point = CGPoint(x: 320, y: 280)
        view.mouseMoved(with: event(.mouseMoved, point)); view.mouseDown(with: event(.leftMouseDown, point)); view.mouseUp(with: event(.leftMouseUp, point))
        try require(view.ready && chosen.isEmpty && finished.isEmpty, "窗口调整模式点选后提前截图")
        view.toolbar.confirm.performClick(nil)
        try require(chosen == [sampleWindow.id] && finished.isEmpty, "未调整窗口的确认丢失窗口截图身份")
        drag(point, CGPoint(x: point.x + 30, y: point.y + 20))
        view.toolbar.confirm.performClick(nil)
        try require(chosen.count == 1 && finished.last! == CGRect(x: 240, y: 200, width: 370, height: 260), "调整窗口后没有改用准确的区域截图")
        key(49)
        try require(!view.ready && view.rectangle.isEmpty && view.outputAppearance?.name == custom.name, "空格切换模式没有重置选区并保留本次样式")
        view.toolbar.cancel.performClick(nil)
        try require(finished.last! == nil, "工具条取消按钮没有取消截图")
        // Route events through AppKit hit testing rather than calling view handlers directly.
        view.windowMode = false; view.adjustable = true; view.redrawSelection()
        let frozenSource = SampleImage.make(width: 1880, height: 1320)
        view.frozenFrame = try FrozenFrame(image: frozenSource, pointSize: root.bounds.size)
        func routedDrag(_ start: CGPoint, _ end: CGPoint) {
            window.sendEvent(event(.leftMouseDown, start))
            window.sendEvent(event(.leftMouseDragged, end))
            window.sendEvent(event(.leftMouseUp, end))
        }
        routedDrag(CGPoint(x: 100, y: 120), CGPoint(x: 600, y: 400))
        try require(view.ready && view.rectangle == CGRect(x: 100, y: 120, width: 500, height: 280), "真实命中路径没有创建选区")
        let panelFrame = window.frame
        routedDrag(CGPoint(x: 300, y: 260), CGPoint(x: 350, y: 290))
        try require(view.rectangle == CGRect(x: 150, y: 150, width: 500, height: 280) && window.frame == panelFrame, "拖动内部没有移动选区，或错误移动了整块遮罩窗口")
        routedDrag(CGPoint(x: 230, y: 150), CGPoint(x: 230, y: 130))
        try require(view.rectangle == CGRect(x: 150, y: 130, width: 500, height: 300), "没有手柄的边线无法缩放")
        try require(view.frozenFrame?.image === frozenSource, "移动选区替换了冻结帧")
        image.isHidden = true // The overlay must display its frame even after the underlying content disappears.
        try snapshot(root, to: directory.appendingPathComponent("selection-frozen-routed.png"))
        let beforeCustom = view.rectangle, beforeFinish = finished.count
        func click(_ control: NSControl) {
            root.layoutSubtreeIfNeeded()
            let point = control.convert(CGPoint(x: control.bounds.midX, y: control.bounds.midY), to: view)
            window.sendEvent(event(.leftMouseDown, point)); window.sendEvent(event(.leftMouseUp, point))
        }
        func action(_ control: NSControl) { _ = control.sendAction(control.action, to: control.target) }
        click(view.toolbar.customize)
        try require(view.styleInspectorOpen && view.bounds.contains(view.toolbar.frame) && view.rectangle == beforeCustom && finished.count == beforeFinish,
                    "自定义入口真实点击未展开或意外确认/改变选区")
        let inspector = view.toolbar.inspector
        func section(_ index: Int) {
            root.layoutSubtreeIfNeeded()
            let control = inspector.sections
            let point = control.convert(CGPoint(x: control.bounds.width * (index == 0 ? 0.25 : 0.75), y: control.bounds.midY), to: view)
            window.sendEvent(event(.leftMouseDown, point)); window.sendEvent(event(.leftMouseUp, point))
            root.layoutSubtreeIfNeeded()
        }
        section(1)
        try require(inspector.sections.selectedSegment == 1 && inspector.background.isHidden && !inspector.padding.isHidden && view.rectangle == beforeCustom && store.preferences == before && finished.count == beforeFinish,
                    "外观页签未正确切页：selected=\(inspector.sections.selectedSegment), backgroundHidden=\(inspector.background.isHidden), paddingHidden=\(inspector.padding.isHidden), regionSame=\(view.rectangle == beforeCustom), preferencesSame=\(store.preferences == before), finished=\(finished.count)")
        try snapshot(root, to: directory.appendingPathComponent("selection-custom-appearance.png"))
        section(0)
        try require(!inspector.background.isHidden && inspector.padding.isHidden, "背景页签没有隐藏外观参数")
        inspector.background.selectedSegment = BackgroundKind.allCases.firstIndex(of: .transparent)!; action(inspector.background)
        try require(!inspector.firstChip.isEnabled && !inspector.secondChip.isEnabled && !inspector.firstColor.isEnabled && !inspector.secondColor.isEnabled && !inspector.angle.isEnabled,
                    "透明背景仍可操作无效的颜色/方向控件")
        inspector.background.selectedSegment = BackgroundKind.allCases.firstIndex(of: .solid)!; action(inspector.background)
        try require(inspector.firstChip.isEnabled && !inspector.secondChip.isEnabled && !inspector.angle.isEnabled, "纯色背景没有只启用起始色")
        let dismissColors = Timer(timeInterval: 0.25, repeats: false) { _ in MainActor.assumeIsolated { inspector.colorMenu?.cancelTracking() } }
        RunLoop.main.add(dismissColors, forMode: .common)
        click(inspector.firstChip); dismissColors.invalidate()
        guard let colorMenu = inspector.colorMenu else { throw DeveloperChecks.CheckFailure("颜色块没有打开色板") }
        colorMenu.performActionForItem(at: 2)
        try require(view.outputAppearance?.style.firstColor.hex == "4A85E8" && view.styleInspectorOpen && finished.count == beforeFinish,
                    "色板点选没有应用本次颜色或意外确认")
        inspector.padding.doubleValue = 137; action(inspector.padding)
        inspector.radius.doubleValue = 23; action(inspector.radius)
        inspector.shadowStrength.doubleValue = 61; action(inspector.shadowStrength)
        inspector.angle.doubleValue = 215; action(inspector.angle)
        inspector.background.selectedSegment = BackgroundKind.allCases.firstIndex(of: .aurora)!; action(inspector.background)
        inspector.frameStyle.selectItem(at: 2); action(inspector.frameStyle)
        inspector.ratio.selectItem(at: CanvasRatio.allCases.firstIndex(of: .wide)!); action(inspector.ratio)
        inspector.firstColor.stringValue = "#2A75C4"; inspector.secondColor.stringValue = "#F2A75B"
        inspector.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: inspector.firstColor))
        guard let customized = view.outputAppearance else { throw DeveloperChecks.CheckFailure("自定义没有生成本次样式") }
        try require(customized.enabled && customized.name == "自定义" && customized.style.padding == 137 && customized.style.radius == 23 && customized.style.shadow == 61 && customized.style.angle == 215 && customized.style.background == .aurora && customized.style.windowFrame && customized.style.windowAppearance == .dark && customized.style.ratio == .wide && customized.style.firstColor.hex == "2A75C4" && customized.style.secondColor.hex == "F2A75B",
                    "自定义控件没有生成完整有效的本次样式")
        try require(store.preferences == before && view.rectangle == beforeCustom && finished.count == beforeFinish, "自定义污染默认预设或提前采集")
        // Wait on bounded conditions, not a single assumed renderer duration.
        for _ in 0..<50 where inspector.preview.image == nil { try await Task.sleep(nanoseconds: 30_000_000) }
        try require(inspector.preview.image != nil, "冻结选区自定义预览没有完成")
        window.makeFirstResponder(inspector.firstColor)
        let fieldReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        window.sendEvent(fieldReturn)
        try require(finished.count == beforeFinish, "颜色输入中的Return意外截图")
        // Reopen if the field responder intentionally finished the inspector.
        if !view.styleInspectorOpen { click(view.toolbar.customize) }
        inspector.firstColor.stringValue = "#GG1234"
        inspector.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: inspector.firstColor))
        section(1)
        try require(inspector.sections.selectedSegment == 0 && !inspector.firstColor.isHidden && view.outputAppearance == customized, "无效颜色被切页隐藏或覆盖有效样式")
        view.toolbar.confirm.performClick(nil)
        try require(finished.count == beforeFinish && view.styleInspectorOpen && view.outputAppearance == customized, "无效颜色被静默用于截图或破坏了最后有效样式")
        window.makeFirstResponder(inspector.firstColor)
        let fieldEscape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
        window.sendEvent(fieldEscape)
        try require(!view.styleInspectorOpen && view.ready && finished.count == beforeFinish && view.outputAppearance == customized, "Esc没有先收起样式面板或丢失有效调整")
        click(view.toolbar.customize); key(36)
        try require(!view.styleInspectorOpen && finished.count == beforeFinish, "面板内Return意外截图")
        click(view.toolbar.customize)
        inspector.padding.doubleValue = 20; action(inspector.padding)
        inspector.padding.doubleValue = 180; action(inspector.padding)
        try await Task.sleep(nanoseconds: 350_000_000)
        let expectedPreview = try StyleCompositor.render(try view.frozenFrame!.cropped(to: view.rectangle), style: view.outputAppearance!.style, previewLimit: 820)
        var previewRect = inspector.preview.bounds
        guard let actualPreview = inspector.preview.image?.cgImage(forProposedRect: &previewRect, context: nil, hints: nil) else { throw DeveloperChecks.CheckFailure("自定义预览丢失") }
        try require(try StyleCompositor.encode(actualPreview) == StyleCompositor.encode(expectedPreview), "连续调整时旧预览覆盖新样式")
        root.layoutSubtreeIfNeeded(); window.displayIfNeeded()
        try require(view.toolbar.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua && inspector.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua,
                    "浅色应用中的选区面板仍强制深色")
        guard let plate = view.toolbar.bitmapImageRepForCachingDisplay(in: view.toolbar.bounds),
              let previewColor = inspector.preview.layer?.backgroundColor.flatMap({ NSColor(cgColor: $0)?.usingColorSpace(.sRGB) }) else { throw DeveloperChecks.CheckFailure("无法检查选区浅色渲染") }
        view.toolbar.cacheDisplay(in: view.toolbar.bounds, to: plate)
        guard let plateColor = plate.colorAt(x: 8, y: 200)?.usingColorSpace(.sRGB) else { throw DeveloperChecks.CheckFailure("选区面板像素为空") }
        try require(min(plateColor.redComponent, plateColor.greenComponent, plateColor.blueComponent) > 0.8 && min(previewColor.redComponent, previewColor.greenComponent, previewColor.blueComponent) > 0.85,
                    "选区卡片或预览留白仍使用暗色底板")
        try snapshot(root, to: directory.appendingPathComponent("selection-custom-style.png"))
        let pixelScale = CGFloat(plate.pixelsWide) / view.toolbar.bounds.width
        for button in [view.toolbar.redraw, view.toolbar.cancel] {
            let point = button.convert(CGPoint(x: 5, y: button.bounds.midY), to: view.toolbar)
            guard let color = plate.colorAt(x: Int(point.x * pixelScale), y: Int(point.y * pixelScale))?.usingColorSpace(.sRGB) else { throw DeveloperChecks.CheckFailure("选区次按钮像素为空") }
            try require(min(color.redComponent, color.greenComponent, color.blueComponent) > 0.8, "选区次按钮像素错误: \(color), button=\(button.title), point=\(point), scale=\(pixelScale)")
        }
        inspector.reset.performClick(nil)
        try require(view.outputAppearance == initial && store.preferences == before, "本次还原没有恢复开始时样式或更改了默认")
        menu.performActionForItem(at: plainIndex)
        inspector.padding.doubleValue = 88; action(inspector.padding)
        try require(view.outputAppearance?.enabled == true && view.outputAppearance?.style.padding == 88, "普通截图中自定义没有自动启用美化")
        view.toolbar.redraw.performClick(nil)
        try require(!view.styleInspectorOpen && inspector.isHidden && !view.ready && view.outputAppearance?.style.padding == 88, "重选没有收起面板并保留本次自定义")
        routedDrag(CGPoint(x: 900, y: 630), CGPoint(x: 650, y: 500))
        click(view.toolbar.customize)
        try require(view.bounds.contains(view.toolbar.frame) && view.toolbar.bounds.contains(inspector.frame), "屏幕边缘展开自定义控件被裁切")
        key(53); key(36)
        try require(finished.count == beforeFinish + 1 && view.outputAppearance?.style.padding == 88, "自定义后确认丢失本次参数")
        view.resetSelection(); view.setFrameSize(CGSize(width: 600, height: 400))
        drag(CGPoint(x: 50, y: 70), CGPoint(x: 500, y: 300)); click(view.toolbar.customize)
        root.layoutSubtreeIfNeeded()
        try require(view.bounds.contains(view.toolbar.frame) && view.toolbar.bounds.contains(view.toolbar.inspectorScroll.frame) && view.toolbar.inspectorScroll.contentSize.height < inspector.bounds.height,
                    "低分辨率画面没有保持主操作可见并允许滚动参数")
        view.stopStylePreview()
        view.setFrameSize(root.bounds.size);view.resetSelection();view.allowsMarkup=true;view.adjustable=false
        view.windowMode=false;view.configureStyles(presets:presets,appearance:initial,confirmTitle:"复制截图")
        let n=finished.count
        view.mouseDown(with:event(.leftMouseDown,.init(x:100,y:105)))
        view.mouseUp(with:event(.leftMouseUp,.init(x:760,y:470),flags:.option))
        try require(view.ready && finished.count==n,"Option 松手未停留")
        let area=view.rectangle
        click(view.toolbar.inkButtons[1]);routedDrag(.init(x:area.minX,y:225),.init(x:350,y:175))
        click(view.toolbar.inkButtons[2]);routedDrag(.init(x:370,y:245),.init(x:530,y:310))
        click(view.toolbar.inkButtons[3]);routedDrag(.init(x:240,y:325),.init(x:425,y:373))
        let solid=NSMenuItem();solid.tag=11;view.inkCommand(solid)
        routedDrag(.init(x:460,y:330),.init(x:560,y:369))
        try require(view.ink.marks.map(\.kind)==[.arrow,.rectangle,.pixelate,.redact] && view.rectangle==area,"实际工具点击与从边缘绘制失效")
        click(view.toolbar.inkButtons[0]);let marks=view.ink.marks
        routedDrag(.init(x:630,y:390),.init(x:646,y:415))
        try require(view.ink.marks==marks && view.rectangle.origin != area.origin,"移动选框移动了标记")
        click(view.toolbar.undoInk)
        try require(view.rectangle==area && view.ink.marks==marks,"选区撤销丢失标记")
        routedDrag(.init(x:370,y:271),.init(x:370,y:271))
        routedDrag(.init(x:370,y:271),.init(x:381,y:278))
        try require(view.ink.marks[1] != marks[1] && view.rectangle==area,"无法移动已选择的对象")
        key(51); try require(view.ink.marks.count==3,"无法删除已选对象")
        click(view.toolbar.undoInk)
        view.redrawSelection();key(53);try require(view.ready && view.ink.marks.count==4,"取消重选丢失标记")
        await view.ink.mosaicTask?.value
        try require(view.ink.mosaic != nil,"马赛克采样未就绪")
        root.layoutSubtreeIfNeeded();window.displayIfNeeded()
        try snapshot(root,to:directory.appendingPathComponent("selection-markup-native.png"))
        let panel = view.inkPanel, original = view.ink.marks
        click(view.toolbar.inkButtons[1])
        routedDrag(.init(x:225,y:200),.init(x:225,y:200))
        try require(view.inkAppearanceValue?.target == .object(original[0].id) && view.ink.marks==original, "绘图时轻点箭身应选中，而不是新画一笔")
        click(panel.chip); click(panel.colors[1]); click(panel.widths[2])
        let blue = RGBColor(hex:"365BDD"), green = RGBColor(hex:"287557")
        try require(!panel.isHidden && view.ink.marks[0].color==blue && view.ink.marks[0].lineWidth==10 && view.ink.marks.dropFirst()==original.dropFirst() && view.ink.weight==3 && view.ink.color==original[0].color,"调箭头串改了已有标记或下一笔")
        let beforeSlide = view.ink.past.count
        click(panel.widths[2]); try require(view.ink.past.count==beforeSlide,"重复设置线宽产生撤销步")
        func sliderPoint(_ fraction:CGFloat)->CGPoint { panel.slider.convert(.init(x:panel.slider.bounds.width*fraction,y:panel.slider.bounds.midY),to:view) }
        for (type,x) in [(NSEvent.EventType.leftMouseDown,0.40),(.leftMouseDragged,0.63),(.leftMouseDragged,0.86),(.leftMouseUp,0.86)] {
            NSApp.postEvent(event(type,sliderPoint(x)),atStart:false)
        }
        try await Task.sleep(for:.milliseconds(120))
        try require(view.ink.past.count==beforeSlide+1 && view.ink.marks[0].lineWidth != 10,"拖动线宽应改变箭头，且只增加一步撤销")
        view.travelInk(redo:false)
        try require(view.ink.marks[0].lineWidth==10 && view.inkAppearanceValue?.target == .object(original[0].id),"撤销线宽丢失原对象")
        window.makeFirstResponder(panel.hex)
        guard let edit = panel.hex.currentEditor() else { throw DeveloperChecks.CheckFailure("无法输入自定义颜色") }
        edit.string="zzzzzz"; window.sendEvent(fieldReturn)
        try require(!panel.isHidden && view.ink.marks[0].color==blue && finished.count==n,"无效 HEX 修改或提前复制")
        click(view.toolbar.confirm);try require(!panel.isHidden && finished.count==n,"无效颜色不应随复制静默丢弃")
        edit.string="987654"; window.sendEvent(fieldReturn)
        try require(view.ink.marks[0].color.hex=="987654" && view.ink.marks[0].lineWidth==10 && finished.count==n,"有效 HEX 未只改色")
        window.sendEvent(fieldEscape)
        try require(panel.isHidden && window.firstResponder === panel.chip && view.ink.selected == 0 && finished.count==n,"Esc 没有返回属性按钮")
        if !window.performKeyEquivalent(with:fieldReturn) {window.sendEvent(fieldReturn)}
        try require(!panel.isHidden && finished.count==n,"返回属性按钮后 Return 提前复制")
        view.travelInk(redo:false)
        window.makeFirstResponder(panel.slider)
        let plus=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,characters:"\u{f703}",charactersIgnoringModifiers:"\u{f703}",isARepeat:false,keyCode:124)!
        window.sendEvent(plus)
        try require(view.ink.marks[0].lineWidth==11,"方向键未以 0.5 pt 微调")
        view.travelInk(redo:false)
        try require(!panel.frame.intersects(view.toolbar.frame) && view.bounds.contains(panel.frame) && view.ink.marks[0].color==blue,"属性挡住主操作或撤销未正确回显")
        root.layoutSubtreeIfNeeded();window.displayIfNeeded()
        try snapshot(root,to:directory.appendingPathComponent("selection-ink-appearance.png"))
        click(panel.close)
        let r=view.ink.marks[1].bounds.pixels(in:view.bounds.size), edge=CGPoint(x:r.minX,y:r.midY)
        routedDrag(edge,edge);click(panel.chip);click(panel.colors[2]);click(panel.widths[0]);click(panel.close)
        try require(view.ink.marks[1].color.hex=="233239" && view.ink.marks[1].lineWidth==4 && view.ink.marks[0].color==blue && view.ink.marks[0].lineWidth==10,"方框未独立修改")
        let objects=view.ink.marks, steps=view.ink.past.count
        click(view.toolbar.inkButtons[1]);click(panel.chip);click(panel.colors[3]);click(panel.widths[0]);click(panel.close)
        try require(view.ink.past.count==steps && view.ink.marks==objects,"改下一笔污染了撤销或已有对象")
        routedDrag(.init(x:580,y:225),.init(x:650,y:260))
        click(view.toolbar.inkButtons[2]);routedDrag(.init(x:590,y:275),.init(x:670,y:309))
        try require(view.ink.marks.count==6 && Array(view.ink.marks.prefix(4))==objects && view.ink.marks.suffix(2).allSatisfy{$0.color==green && $0.lineWidth==4},"新箭头、方框没有采用下一笔属性")
        click(view.toolbar.confirm);try require(finished.count==n+1 && finished.last! == area,"有标记时确认失效")
        view.resetSelection();view.adjustable=true;view.windowMode=true
        let cornerWindow=CaptureWindow(id:77,title:"生成的小窗口",frame:CGRect(x:855,y:8,width:78,height:62))
        view.windows=[cornerWindow];view.restoreRecordingSelection(cornerWindow.frame,windowID:cornerWindow.id)
        click(view.toolbar.inkButtons[2]);click(panel.chip);click(panel.colors[1]);click(panel.close)
        routedDrag(.init(x:864,y:17),.init(x:918,y:53))
        routedDrag(.init(x:897,y:17),.init(x:897,y:17));click(panel.chip)
        try require(view.inkAppearanceValue?.target == .object(view.ink.marks[0].id) && !panel.isHidden && view.bounds.contains(panel.frame) && !panel.frame.intersects(view.toolbar.confirm.convert(view.toolbar.confirm.bounds,to:view)),"小窗口边缘的目标或复制按钮不可达")
        click(view.toolbar.confirm);try require(chosen.last==77,"属性打开时点击复制未提交所选窗口")
        return ["appearance-edge-window", "appearance-object-target-and-width", "appearance-real-slider-single-undo", "appearance-hex-and-escape", "appearance-box-isolation", "appearance-next-pen-and-continuous-draw", "selection-markup-option-tools","selection-markup-edit-undo","selection-markup-confirm", "selection-release-waits-for-confirmation", "selection-move-keeps-size", "selection-resize-handles", "selection-keyboard-nudge", "selection-style-menu-and-plain-mode", "selection-style-does-not-replace-default", "selection-native-style-menu-opens-and-closes", "selection-return-confirms-once", "selection-redraw-retains-style", "selection-toolbar-fits-display-edge", "selection-toolbar-confirm-and-cancel", "selection-invalid-area-stays-open", "quick-selection-still-captures-on-release", "window-selection-waits-and-keeps-identity", "adjusted-window-becomes-region", "selection-space-reset-retains-style", "selection-appkit-hit-test-create", "selection-appkit-move-not-panel", "selection-full-edge-resize", "selection-keeps-frozen-frame", "selection-custom-native-button-opens", "selection-custom-all-controls-and-colors", "selection-custom-keeps-default-and-region", "selection-custom-invalid-color-blocks-confirmation", "selection-custom-escape-and-return-do-not-capture", "selection-custom-preview-latest-wins", "selection-custom-reset-and-enable-from-plain", "selection-custom-redraw-retains-and-edge-fits", "selection-custom-color-palette", "selection-custom-text-field-keyboard", "selection-light-interface-and-preview", "selection-custom-section-native-routing", "selection-custom-invalid-color-keeps-section", "selection-secondary-button-pixels"]
    }
    private static func require(_ value: Bool, _ message: String) throws { if !value { throw DeveloperChecks.CheckFailure(message) } }
    private static func snapshot(_ view: NSView, to url: URL) throws {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw DeveloperChecks.CheckFailure("选区界面预览分配失败") }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let pixels = bitmap.cgImage else { throw DeveloperChecks.CheckFailure("选区界面预览为空") }
        try StyleCompositor.encode(pixels).write(to: url, options: .atomic)
    }
}

extension SelectionChecks {
    static func delivery(app:AppController,board:NSPasteboard,directory:URL) async throws {
        let controller=SelectionController()
        defer { controller.cancel() }
        var frames:[CGDirectDisplayID:FrozenFrame]=[:]
        for screen in NSScreen.screens {
            let id=(screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber).uint32Value
            let size=screen.frame.size
            frames[id]=try FrozenFrame(image:SampleImage.make(width:Int(size.width),height:Int(size.height)),pointSize:size)
        }
        let appearance=SelectionAppearance(style:CaptureStyle(),enabled:false,name:"原图")
        var attempts=0,completed=0
        controller.begin(adjustable:true,appearance:appearance,frames:frames,markup:true,submitMarked:{ result in
            attempts+=1
            if attempts==1 { throw CaptureFailure.clipboard }
            try await app.acceptMarked(result)
        }) { _ in completed+=1 }
        guard let view=NSApp.windows.compactMap({$0.contentView as? SelectionView}).first(where:{$0.window?.isVisible==true}) else { throw DeveloperChecks.CheckFailure("测试选区未显示") }
        let crop=CGRect(x:70,y:90,width:300,height:220)
        view.restoreRecordingSelection(crop,windowID:nil)
        let w=view.bounds.width,h=view.bounds.height
        let annotation=Annotation(kind:.redact,start:UnitPoint(100/w,120/h),end:UnitPoint(200/w,200/h))
        let arrow=Annotation(kind:.arrow,start:UnitPoint(90/w,115/h),end:UnitPoint(155/w,115/h))
        view.ink.marks=[annotation,arrow];view.ink.selected=1;view.refresh()
        view.setInkAppearance(.object(arrow.id),.color(RGBColor(hex:"365BDD")))
        view.setInkAppearance(.object(arrow.id),.width(5))
        let expected=view.ink.marks, originalChange=board.changeCount
        view.confirmSelection()
        for _ in 0..<100 where view.outputError==nil { try await Task.sleep(for:.milliseconds(10)) }
        try require(view.outputError != nil && view.ready && view.ink.marks==expected && board.changeCount==originalChange && completed==0,"失败没有保留原选区或改写剪贴板")
        view.confirmSelection()
        for _ in 0..<150 where completed==0 { try await Task.sleep(for:.milliseconds(20)) }
        guard completed==1,attempts==2,let document=app.lastDocument,let data=board.data(forType:.png) else { throw DeveloperChecks.CheckFailure("重试没有提交标注截图") }
        let snapshot=try await document.projectSnapshot()
        try require(snapshot.version==2 && snapshot.edits.annotations.map(\.id)==[annotation.id,arrow.id] && snapshot.edits.annotations.last?.color.hex=="365BDD" && snapshot.edits.annotations.last?.lineWidth==5 && document.original.width==300 && board.data(forType:.tiff) != nil,"剪贴板格式、源尺寸或项目标记丢失")
        let rendered=try await document.rendered(), png=try StyleCompositor.decode(data)
        try data.write(to:directory.appendingPathComponent("selection-ink-copy.png"))
        guard let sample=png.cropping(to:CGRect(x:45,y:25,width:1,height:1)),
              let rgba=CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw DeveloperChecks.CheckFailure("无法读取复制图像")}
        rgba.draw(sample,in:CGRect(x:0,y:0,width:1,height:1))
        let pixel=Array(UnsafeBufferPointer(start:rgba.data!.assumingMemoryBound(to:UInt8.self),count:4))
        try require(pixel==[54,91,221,255],"1× PNG 箭身不是设定的 #365BDD：\(pixel)")
        let saved=try await app.prepareExport(document)
        let reopened=try CaptureProject.decode(snapshot.encoded())
        let restored=try CaptureDocument.restore(reopened,image:reopened.image())
        let restoredPixels=try await restored.rendered()
        try require(try saved.data==data && StyleCompositor.encode(restoredPixels)==StyleCompositor.encode(png),"PNG 导出或项目重开与复制图像不一致")
        try require(try StyleCompositor.encode(rendered)==StyleCompositor.encode(png),"私有剪贴板与编辑器输出不一致")
        try require(try StyleCompositor.encode(rendered) != StyleCompositor.encode(document.original),"遮挡未写入复制结果")
    }
}
