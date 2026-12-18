import AppKit
import CoreImage
import CaptureCore

extension AfterFlowChecks {
    static func waitFor(_ operation: String, until done: () -> Bool) async throws {
        for _ in 0..<400 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure("等待超时：" + operation)
    }

    private static func testCode(_ text: String) throws -> CGImage {
        guard let generator = CIFilter(name: "CIQRCodeGenerator") else { throw Failure("无法生成测试码") }
        generator.setValue(Data(text.utf8), forKey: "inputMessage")
        generator.setValue("M", forKey: "inputCorrectionLevel")
        guard let symbol = generator.outputImage else { throw Failure("测试码为空") }
        let qr = symbol.transformed(by: CGAffineTransform(scaleX: 16, y: 16))
        let extent = qr.extent.insetBy(dx: -64, dy: -64)
        let canvas = qr.composited(over: CIImage(color: .white).cropped(to: extent))
        guard let image = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(canvas, from: extent) else {
            throw Failure("测试码没有像素")
        }
        return image
    }

    static func reading(_ app: AppController, directory: URL) async throws -> [String] {
        let board = app.clipboard
        let count = board.changeCount
        let payload = "capture-demo-id"
        let code = try testCode(payload)
        let size = CGSize(width: code.width, height: code.height)
        let frame = try FrozenFrame(image: code, pointSize: size)
        guard let screen = NSScreen.main else { throw Failure("缺少阅读测试窗口") }
        let appearance = SelectionAppearance(style: CaptureStyle(), enabled: false, name: "普通")
        var selection = ScreenSelection(displayID: 0, rectangle: CGRect(origin: .zero, size: size), scale: 1,
            screen: screen, appearance: appearance, frozenFrame: frame, intent: .privacy)
        let plain = try await selection.recognizeCrop()
        try require(plain.codes == [payload] && plain.lines.isEmpty && plain.privacyCandidates.first?.text == "二维码 1",
                    "纯码未定位或检查列表显示了内容")
        selection.marks = [Annotation(kind: .redact, start: UnitPoint(0.42, 0.42), end: UnitPoint(0.58, 0.58))]
        let partial = try await selection.recognizeCrop()
        let partialEdits = frame.edits(for: selection.rectangle, marks: selection.marks)
        let exposed = try await Task.detached {
            try TextRecognition.recognize(EditedImageRenderer.render(code, edits: partialEdits))
        }.value
        try require(exposed.codes == [payload] && partial.codes.isEmpty && partial.symbols.first?.hidden == true
                    && partial.text.isEmpty, "未覆盖局部遮挡仍可还原的测试码，或泄露了载荷")
        let review = app.privacyReview
        let task = Task { [selection] in try await app.acceptMarked(selection) }
        defer { review.cancel(); task.cancel() }
        try await waitFor("二维码隐私检查") { review.window != nil && (review.stage == .choosing || review.stage == .failed) }
        guard let panel = review.window, let host = panel.contentView, review.lines.count == 1,
              let item = review.lines.first, item.isCode, item.text == "二维码 1", item.text != payload else {
            throw Failure("检查列表遗漏局部遮挡二维码，或不应出现载荷")
        }
        panel.setContentSize(panel.contentMinSize)
        panel.appearance = NSAppearance(named: .aqua)
        review.drawing = true
        try await Task.sleep(for: .milliseconds(140))
        host.layoutSubtreeIfNeeded()
        func drag(_ points: [CGPoint]) throws {
            for (index, point) in points.enumerated() {
                let type: NSEvent.EventType = index == 0 ? .leftMouseDown : (index == points.count - 1 ? .leftMouseUp : .leftMouseDragged)
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: index + 1, clickCount: 1, pressure: 1) else { throw Failure("补画事件无效") }
                panel.sendEvent(event)
            }
        }
        try drag([CGPoint(x: 93, y: 319), CGPoint(x: 104, y: 307), CGPoint(x: 126, y: 291), CGPoint(x: 126, y: 291)])
        try await Task.sleep(for: .milliseconds(100))
        try require(review.manual.count == 1 && review.manual[0].x < 0.15 && review.manual[0].y < 0.14,
                    "在缩放预览上拖动未补画或错误使用了留白坐标")
        review.undoMask()
        try require(review.manual.isEmpty && !review.addMask(UnitRect(x: -0.3)) && board.changeCount == count, "撤销补画遗漏或越界遮挡未被拒绝")
        let corner = UnitRect(x: 0, y: 0, width: 0.11, height: 0.11)
        try require(review.addMask(corner), "无法补画边角")
        review.toggle(item); review.accept()
        try require(review.stage == .confirmOmissions && board.changeCount == count, "手工补画跳过了略过确认")
        review.revise(); review.toggle(item)
        try await Task.sleep(for: .milliseconds(160))
        try SelectionChecks.snapshot(host, to: directory.appendingPathComponent("privacy-code-manual.png"))
        review.accept()
        try await task.value
        guard let png = board.data(forType: .png) else { throw Failure("审核没有交付 PNG") }
        let delivered = try StyleCompositor.decode(png)
        let verified = try await Task.detached { try TextRecognition.recognize(delivered) }.value
        let bitmap = NSBitmapImageRep(cgImage: delivered)
        func dark(_ x: Double, _ y: Double) -> Bool {
            (bitmap.colorAt(x: Int(x * size.width), y: Int(y * size.height))?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.15
        }
        try require(verified.symbols.isEmpty && dark(0.05, 0.05) && dark(0.18, 0.18) && dark(0.82, 0.82) && !dark(0.95, 0.05),
                    "确认后码仍可识别、覆盖不全或补画偏移")
        try png.write(to: directory.appendingPathComponent("privacy-code-result.png"))
        try await readerControls(board: board, directory: directory)
        try await readerTightSpace(board: board, directory: directory)
        try await quickCode(code, payload: payload, board: board, directory: directory)
        return ["review-code-opaque-delivery", "review-drag-mask-undo-omission", "qr-partially-covered-payload-withheld",
                "qr-only-quick-inspect-confirm", "reader-duplicate-utf16-focus-copy", "reader-undo-mask-and-stale",
                "reader-code-without-payload", "reader-corrected-disconnect", "reader-keyboard-and-reflow"]
    }

    private static func quickCode(_ code: CGImage, payload: String, board: NSPasteboard, directory: URL) async throws {
        var frames: [CGDirectDisplayID: FrozenFrame] = [:]
        let box = CGRect(x: 42, y: 65, width: 360, height: 360)
        for screen in NSScreen.screens {
            let size = screen.frame.size
            guard let display = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
                  let ctx = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw Failure("缺少合成二维码测试屏")
            }
            ctx.scaleBy(x: 2, y: 2)
            ctx.setFillColor(gray: 0.96, alpha: 1); ctx.fill(CGRect(origin: .zero, size: size))
            ctx.interpolationQuality = .none
            ctx.draw(code, in: CGRect(x: box.minX, y: size.height - box.maxY, width: box.width, height: box.height))
            guard let image = ctx.makeImage() else { throw Failure("测试画布为空") }
            frames[display] = try FrozenFrame(image: image, pointSize: size)
        }
        let controller = SelectionController()
        defer { controller.cancel() }
        let before = board.changeCount
        controller.begin(adjustable: true, appearance: SelectionAppearance(style: CaptureStyle(), enabled: false, name: "普通"),
            frames: frames, markup: true, clipboard: board, submitMarked: { _ in throw Failure("纯二维码不应走直接复制") }) { _ in }
        guard let view = NSApp.windows.compactMap({ $0.contentView as? SelectionView }).first(where: { $0.window?.isVisible == true }),
              let window = view.window else { throw Failure("没有可操作的阅读浮层") }
        view.restoreRecordingSelection(box, windowID: nil)
        let shortcut = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift, .command],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "C", charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8)!
        try require(window.performKeyEquivalent(with: shortcut), "未响应快捷取字")
        try await waitFor("纯码面板") { view.reader != nil || view.outputError != nil }
        guard let reader = view.reader, reader.detail.string == payload, board.changeCount == before else {
            throw Failure("纯码被自动复制、报空或没有显示供核对的内容")
        }
        try SelectionChecks.snapshot(reader, to: directory.appendingPathComponent("reader-code.png"))
        reader.copyButton.performClick(nil)
        try require(!controller.isSelecting && board.string(forType: .string) == payload, "确认取码未写入隔离剪贴板")
    }
}

extension AfterFlowChecks {
    private static func readerTightSpace(board: NSPasteboard, directory: URL) async throws {
        let area = CGRect(x: 0, y: 0, width: 586, height: 516)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 586, pixelsHigh: 516, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let caption = "03    /    Capture     把一段话放在图中间，选取其中一行。"
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(white: 0.95, alpha: 1).setFill(); area.fill()
        (caption as NSString).draw(at: CGPoint(x: 42, y: 264), withAttributes: [
            .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        let line = RecognizedLine(text: caption, bounds: UnitRect(x: 0.07, y: 0.439, width: 0.78, height: 0.054))
        let viewport = SelectionView(frame: area)
        viewport.frozenFrame = try FrozenFrame(image: bitmap.cgImage!, pointSize: area.size)
        viewport.allowsMarkup = true; viewport.colorBoard = board; viewport.scale = 1
        viewport.configureStyles(presets: [], appearance: SelectionAppearance(style: CaptureStyle(), enabled: false, name: "普通"), confirmTitle: "复制")
        let panel = SelectionPanel(contentRect: area, styleMask: [.borderless,.nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.contentView = viewport; panel.center()
        panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        let reader = SelectionReader(content: RecognizedContent(lines: [line], symbols: []), crop: area, area: area, clipboard: board)
        viewport.restoreRecordingSelection(area, windowID: nil)
        viewport.cancelRecognition = {}; viewport.toolbar.isHidden = true; viewport.hideInkControls()
        viewport.showReader(reader)
        reader.focus(0)
        try await Task.sleep(for: .milliseconds(60))
        try require(!reader.map.isHidden && !reader.frame.intersects(reader.map.boxes[0]) &&
                    reader.bounds.contains(reader.copyButton.frame) && reader.frame.height < 306 && area.contains(reader.frame),
                    "窄屏定位时阅读面板仍遮住文字或丢失操作")
        try SelectionChecks.snapshot(viewport, to: directory.appendingPathComponent("reader-narrow.png"))
        reader.dismiss()
        try require(reader.frame.height == 306 && reader.map.picked == nil, "退出定位后阅读面板未恢复")
    }

    private static func readerControls(board: NSPasteboard, directory: URL) async throws {
        let area = CGRect(x: 0, y: 0, width: 932, height: 548)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 932, pixelsHigh: 548, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let payload = "capture-demo-id"
        let qr = try testCode(payload)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor(white: 0.94, alpha: 1).setFill(); area.fill()
        let crop = CGRect(x: 55, y: 54, width: 436, height: 436)
        NSColor.white.setFill(); CGRect(x: crop.minX, y: area.height - crop.maxY, width: crop.width, height: crop.height).fill()
        let texts = ["📋  订单摘要", "DEMO   00274", "DEMO   00274"]
        let lines = texts.enumerated().map { index, text in
            let y = CGFloat(34 + 48 * index)
            (text as NSString).draw(at: CGPoint(x: crop.minX + 38, y: area.height - crop.minY - y - 27), withAttributes: [
                .font: NSFont.systemFont(ofSize: index == 0 ? 22 : 18, weight: index == 0 ? .semibold : .regular),
                .foregroundColor: NSColor.black])
            return RecognizedLine(text: text, bounds: UnitRect(x: 38 / 436, y: y / 436, width: 126 / 436, height: 28 / 436))
        }
        for i in [0, 1] {
            NSGraphicsContext.current?.cgContext.draw(qr, in: CGRect(x: crop.minX + 10 + CGFloat(i * 206),
                y: area.height - crop.maxY + 25, width: 210, height: 210))
        }
        NSGraphicsContext.restoreGraphicsState()
        var symbols = [0, 1].map { index in
            RecognizedLine(text: payload, bounds: UnitRect(x: (45 + Double(index * 206)) / 436, y: 236 / 436,
                width: 140 / 436, height: 140 / 436), kind: .code(index + 1, protected: false))
        }
        let sheet = bitmap.cgImage!
        let recognized = try await Task.detached { try TextRecognition.recognize(sheet) }.value
        try require(recognized.codes == [payload, payload] && recognized.symbols[0].bounds != recognized.symbols[1].bounds,
                    "合成图中的两个同值二维码未分别解码定位")
        let view = SelectionView(frame: area)
        view.frozenFrame = try FrozenFrame(image: sheet, pointSize: area.size)
        view.allowsMarkup = true; view.colorBoard = board; view.scale = 1
        view.configureStyles(presets: [], appearance: SelectionAppearance(style: CaptureStyle(), enabled: false, name: "普通"), confirmTitle: "复制")
        let panel = SelectionPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.contentView = view; panel.center()
        panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        view.restoreRecordingSelection(crop, windowID: nil)
        func show() -> SelectionReader {
            view.cancelRecognition = { [weak view] in view?.cancelRecognition = nil; view?.refresh() }
            view.toolbar.isHidden = true; view.hideInkControls(); view.refresh()
            let reader = SelectionReader(content: RecognizedContent(lines: lines, symbols: symbols), crop: crop, area: area, clipboard: board)
            reader.onClose = view.cancelRecognition; reader.onCopied = view.cancelRecognition
            view.showReader(reader)
            return reader
        }
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            try require(panel.performKeyEquivalent(with: event), "阅读面板没有处理键盘输入")
        }
        let before = board.changeCount
        let reader = show()
        let line = reader.map.boxes[2]
        let target = view.convert(CGPoint(x: line.midX, y: line.midY), to: nil)
        reader.map.mouseMoved(with: NSEvent.mouseEvent(with: .mouseMoved, location: target, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!)
        try require(reader.map.hover == 2 && !reader.map.action.isHidden && board.changeCount == before, "悬停没有行操作或提前复制")
        try await click(target, in: panel)
        let range = reader.editor.selectedRange()
        try require(reader.map.picked == 2 && range == (reader.editor.string as NSString).range(of: texts[2], options: .backwards)
            && view.toolbar.isHidden && !reader.frame.intersects(line) && board.changeCount == before, "同文异行、表情字符定位错误或面板遮挡目标")
        try SelectionChecks.snapshot(view, to: directory.appendingPathComponent("reader-row.png"))
        let other = (reader.editor.string as NSString).range(of: texts[1])
        reader.editor.setSelectedRange(NSRange(location: other.location + 3, length: 2))
        try require(reader.map.picked == 1 && reader.mask.isEnabled, "部分选字后遮挡仍定位到另一行")
        reader.editor.setSelectedRange(NSRange(location: other.location, length: range.location + 1 - other.location))
        try require(!reader.mask.isEnabled && reader.map.picked == nil, "跨行选择仍可误遮挡一行")
        try key(48, "\t")
        try require(reader.map.picked == 0, "Tab 未定位到第一行")
        try key(48, "\t", .shift)
        try require(reader.map.picked == 4 && reader.detail.string == payload, "⇧Tab 不能倒序定位到二维码")
        try key(53, "\u{1b}")
        try require(view.reader === reader && reader.map.picked == nil, "Esc 未优先取消行定位")
        reader.locator.selectItem(at: 5)
        _ = reader.locator.sendAction(reader.locator.action, to: reader.locator.target)
        try require(reader.map.picked == 4 && reader.detail.string == payload && board.changeCount == before, "重复码按内容合并或键盘定位失败")
        panel.appearance = NSAppearance(named: .darkAqua)
        try await Task.sleep(for: .milliseconds(70))
        try SelectionChecks.snapshot(view, to: directory.appendingPathComponent("reader-duplicate-code.png"))
        try key(36, "\r", .option)
        try require(view.reader == nil && view.ink.marks.count == 1 && view.ink.marks[0].kind == .redact &&
                    view.ink.marks[0].bounds.center.x > crop.midX / area.width && board.changeCount == before, "遮挡选错码或同时复制")
        reader.copyResult()
        try require(board.changeCount == before, "已经失效的阅读面板仍能复制")
        view.travelInk(redo: false)
        try require(view.ink.marks.isEmpty && view.rectangle == crop, "撤销实心遮挡影响了原选区")
        let viaKeyboard = show()
        viaKeyboard.focus(1)
        let part = (viaKeyboard.editor.string as NSString).range(of: "00274")
        viaKeyboard.editor.setSelectedRange(part)
        try key(8, "c", .command)
        try require(view.reader == nil && board.string(forType: .string) == "00274", "⌘C 未交付选中的片段")
        symbols[1] = RecognizedLine(text: "", bounds: symbols[1].bounds, kind: .code(2, protected: false))
        let missing = show()
        missing.focus(4)
        try require(!missing.copyButton.isEnabled && missing.mask.isEnabled, "不能解码却能复制，或未提供遮挡")
        missing.focus(1)
        missing.editor.insertText("校对后的编号", replacementRange: missing.editor.selectedRange())
        try require(!missing.mask.isEnabled && missing.map.isHidden && missing.editor.string.contains("校对后的编号"),
                    "校对正文后仍可能按旧位置遮挡")
        missing.copyAll.performClick(nil)
        try require(board.string(forType: .string) == "📋  订单摘要\n校对后的编号\nDEMO   00274\n" + payload,
                    "复制全部没有使用校对稿或写入了占位内容")
        let last = show()
        last.focus(1)
        last.map.action.performClick(nil)
        try require(board.string(forType: .string) == texts[1] && view.reader == nil, "图上复制这行没有只交付一行")
    }
}
