import AppKit
import CaptureCore

/// Fixed denominator: the three common subjects each have eight positive scenes. The
/// remaining twelve are abstentions, including two similar messages and cropped content.
@MainActor
enum ContentFitChecks {
    typealias Failure = DeveloperChecks.CheckFailure
    private struct Outcome: Codable {
        let scene: Int, type: String, scale: Int, proposed: Bool, valid: Bool
        let edgeError: CGFloat?, elapsedMS: Double
    }
    static func benchmark(_ directory: URL) async throws -> [String] {
        var series = [Outcome]()
        var pilot = [Outcome]()
        for scale in [1, 2] {
            for i in 0..<36 {
                let sample = try scene(i, scale)
                let name = ["bubble", "card", "control", "ambiguous"][min(3, i / 8)]
                series.append(try await probe(scene: i, name: name, scale: scale, frame: sample.frame,
                                              selection: sample.selection, expected: sample.expected))

                // Lab only. A pointer has no coarse selection as input. Test the SAME visible
                // target at three positions, without giving the detector its expected bounds.
                if let goal = sample.expected {
                    for (anchor, x) in [("left", 0.2), ("center", 0.5), ("right", 0.8)] {
                        let pointer = CGPoint(x: goal.minX + goal.width * x, y: goal.midY)
                        let local = CGRect(x: pointer.x - 180, y: pointer.y - 72, width: 360, height: 144)
                            .intersection(CGRect(origin: .zero, size: sample.frame.pointSize))
                        pilot.append(try await probe(scene: i, name: anchor, scale: scale, frame: sample.frame,
                                                     selection: local, expected: goal, pointer: pointer))
                    }
                }
                if [0, 11, 18, 24].contains(i) && scale == 1 {
                    try StyleCompositor.encode(sample.frame.image).write(to: directory.appendingPathComponent("fit-\(name).png"))
                }
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(series).write(to: directory.appendingPathComponent("fit-benchmark.json"))
        try encoder.encode(pilot).write(to: directory.appendingPathComponent("fit-hover-pilot.json"))
        for scale in [1, 2] {
            let items = series.filter { $0.scale == scale }
            let hits = items.filter { $0.scene < 24 && $0.valid }.count
            let abstentions = items.filter { $0.scene >= 24 && $0.valid }.count
            let mistakes = items.filter { $0.proposed && !$0.valid }.map(\.scene)
            guard hits >= 21, abstentions == 12, mistakes.isEmpty else {
                throw Failure("贴合实验 \(scale)× 命中 \(hits)/24，放弃 \(abstentions)/12，误选 \(mistakes)")
            }
        }
        try await interact(directory)
        return ["fit-clear-24-and-reject-12-at-1x-2x", "fit-preview-cancel-undo", "fit-ambiguous-fixed-marked",
                "fit-segment-ink-and-hits"]
    }

    private static func probe(scene: Int, name: String, scale: Int, frame: FrozenFrame, selection: CGRect,
                              expected: CGRect?, pointer: CGPoint? = nil) async throws -> Outcome {
        let start = ProcessInfo.processInfo.systemUptime
        let result = try await Task.detached {
            let box = try ContentFit.proposal(in: frame, selection: selection)
            if let pointer, box?.contains(pointer) != true { return nil as CGRect? }
            return box
        }.value
        let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
        let error = result.flatMap { actual in
            expected.map { goal in
                max(abs(actual.minX - goal.minX), abs(actual.minY - goal.minY),
                    abs(actual.maxX - goal.maxX), abs(actual.maxY - goal.maxY))
            }
        }
        let valid: Bool
        if let expected, let result, let error {
            valid = error <= 2 && result.contains(expected) && selection.contains(result)
        } else { valid = result == nil && expected == nil }
        return Outcome(scene: scene, type: name, scale: scale, proposed: result != nil, valid: valid,
                       edgeError: error, elapsedMS: elapsed)
    }

    private static func interact(_ directory: URL) async throws {
        let sample = try scene(5, 2)
        let area = CGRect(x: 0, y: 0, width: 868, height: 510)
        func stage(_ frame: FrozenFrame) throws -> FrozenFrame {
            guard let ctx = CGContext(data: nil, width: Int(area.width * 2), height: Int(area.height * 2),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure("缺少合成区域") }
            ctx.setFillColor(gray: 0.13, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
            ctx.draw(frame.image, in: CGRect(x: 430, y: 298, width: 876, height: 424))
            guard let image = ctx.makeImage() else { throw Failure("合成选区为空") }
            return try FrozenFrame(image: image, pointSize: area.size)
        }
        let view = SelectionView(frame: area)
        view.frozenFrame = try stage(sample.frame)
        view.allowsMarkup = true; view.scale = 2; view.adjustable = true
        view.configureStyles(presets: [], appearance: SelectionAppearance(style: CaptureStyle(), enabled: false, name: "普通"), confirmTitle: "复制")
        let panel = SelectionPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.contentView = view
        panel.center(); panel.makeKeyAndOrderFront(nil)
        defer { panel.close() }
        var deliveries = 0
        view.onFinish = { _ in deliveries += 1 }
        let crop = sample.selection.offsetBy(dx: 215, dy: 149)
        view.restoreRecordingSelection(crop, windowID: nil)
        func preview() async throws -> FitPreview {
            view.editSize()
            guard let fields = view.sizePanel, fields.fit.isEnabled else { throw Failure("尺寸浮层缺少贴合入口") }
            fields.fit.performClick(nil)
            try await AfterFlowChecks.waitFor("贴合虚线") { fields.proposal != nil || fields.fit.isEnabled }
            guard let proposal = fields.proposal, crop.contains(proposal.candidate),
                  proposal.candidate != crop, view.rectangle == crop else { throw Failure("贴合没有预览，或擅自改写框选") }
            return proposal
        }
        let first = try await preview()
        try SelectionChecks.snapshot(view, to: directory.appendingPathComponent("fit-preview.png"))
        view.cancelOperation(nil)
        try AfterFlowChecks.require(view.sizePanel == nil && first.superview == nil && view.rectangle == crop &&
                                    view.ink.past.isEmpty, "取消贴合未保留原框")
        let second = try await preview()
        let p = view.convert(CGPoint(x: second.candidate.midX, y: second.candidate.midY), to: nil)
        try await AfterFlowChecks.click(p, in: panel)
        try AfterFlowChecks.require(view.rectangle == second.candidate && view.sizePanel == nil && view.ink.past.count == 1,
                                    "点虚线框内没有采用范围")
        view.travelInk(redo: false)
        try AfterFlowChecks.require(view.rectangle == crop, "贴合无法还原")
        let third = try await preview()
        panel.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        try AfterFlowChecks.require(view.rectangle == third.candidate && deliveries == 0, "回车采用没有生效或重复交付")
        view.travelInk(redo: false)
        view.editSize()
        view.sizePanel?.fit.performClick(nil); view.cancelOperation(nil)
        try await Task.sleep(for: .milliseconds(100))
        try AfterFlowChecks.require(view.sizePanel == nil && view.rectangle == crop &&
            !view.subviews.contains(where: { $0 is FitPreview }), "退出后出现旧的分析建议")
        view.fixedSize = CapturePixelSize(399, 153)
        view.editSize()
        try AfterFlowChecks.require(view.sizePanel?.fit.isEnabled == false, "固定尺寸仍能贴合")
        view.cancelOperation(nil); view.fixedSize = nil
        view.ink.marks = [Annotation(kind: .redact, start: UnitPoint(0, 0), end: UnitPoint(1, 1))]
        view.editSize()
        try AfterFlowChecks.require(view.sizePanel?.fit.isEnabled == false, "已有遮挡仍尝试读取原始范围")
        view.cancelOperation(nil); view.ink.marks = []
        let ambiguous = try scene(24, 2)
        let initial = ambiguous.selection.offsetBy(dx: 215, dy: 149)
        view.frozenFrame = try stage(ambiguous.frame)
        panel.appearance = NSAppearance(named: .darkAqua)
        view.restoreRecordingSelection(initial, windowID: nil)
        view.editSize()
        guard let fields = view.sizePanel else { throw Failure("无法打开多条气泡选区") }
        fields.fit.performClick(nil)
        try await AfterFlowChecks.waitFor("多目标保留") { fields.fit.isEnabled }
        try AfterFlowChecks.require(fields.proposal == nil && fields.fit.state == .off && fields.status.stringValue.contains("原框") &&
                                initial == view.rectangle && deliveries == 0, "误选多条气泡或误交付")
        let snapshot = directory.appendingPathComponent("fit-rejected.png")
        try SelectionChecks.snapshot(fields, to: snapshot)
        try await checkRatio(fields, in: panel, snapshot: snapshot)
        fields.dismiss()
    }

    // Verify the rendered control, not just its layout rectangle. A native bezel
    // drawn underneath the custom track used to leak beyond its trailing edge.
    private static func checkRatio(_ fields: PixelSizePanel, in panel: NSWindow, snapshot: URL) async throws {
        let ratio = fields.ratio
        guard let image = NSBitmapImageRep(data: try Data(contentsOf: snapshot)) else {
            throw Failure("无法读取比例按钮的渲染")
        }
        let scale = CGFloat(image.pixelsWide) / fields.bounds.width
        func sample(_ x: CGFloat) throws -> NSColor {
            guard let color = image.colorAt(x: Int(x * scale), y: Int(ratio.frame.midY * scale))?.usingColorSpace(.sRGB)
            else { throw Failure("比例按钮超出面板") }
            return color
        }
        let reference = try sample(ratio.frame.minX - 8)
        var delta: CGFloat = 0
        for dx in 1...8 {
            let color = try sample(ratio.frame.maxX + CGFloat(dx))
            delta = max(delta, abs(color.redComponent - reference.redComponent),
                        abs(color.greenComponent - reference.greenComponent), abs(color.blueComponent - reference.blueComponent))
        }
        // Hit both edges as well as the centre. Each success must reach the real
        // target/action and change the linked height; no synthetic selectedSegment.
        let width = ratio.bounds.width / 5
        let factors: [Double] = [1, 1, 4.0/3, 16.0/9, 9.0/16]
        for x in [0.5, 0.15, 0.85] {
            for index in [1, 2, 3, 4, 0] {
                let point = ratio.convert(CGPoint(x: (CGFloat(index) + x) * width, y: ratio.bounds.midY), to: nil)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { throw Failure("无法构造比例点击") }
                    NSApp.postEvent(event, atStart: false)
                }
                try await Task.sleep(for: .milliseconds(65))
                let height = (fields.w.doubleValue / factors[index]).rounded()
                guard ratio.selectedSegment == index, index == 0 || fields.h.doubleValue == height else {
                    throw Failure("比例第 \(index+1) 项 \(x) 处命中第 \(ratio.selectedSegment+1) 项或未联动")
                }
            }
        }
        try AfterFlowChecks.require(delta <= 0.01, "比例底框溢出：色差 \(delta)")
    }

    private static func scene(_ number: Int, _ factor: Int) throws -> (frame: FrozenFrame, selection: CGRect, expected: CGRect?) {
        let scale = CGFloat(factor), size = CGSize(width: 438, height: 212), variant = number % 8
        guard let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure("无法绘制贴合样本") }
        ctx.translateBy(x: 0, y: size.height * scale)
        ctx.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let dark = variant % 2 == 1
        let back = NSColor(white: dark ? 0.13 : 0.93, alpha: 1)
        let ink = dark ? NSColor.white : NSColor.black
        let paper = NSColor(white: dark ? 0.26 : 1, alpha: 1)
        let blue = NSColor(srgbRed: 0.12, green: 0.38, blue: 0.88, alpha: 1)
        let page = CGRect(origin: .zero, size: size)
        if variant == 3 || variant == 6 {
            let end = NSColor(white: dark ? 0.08 : 0.85, alpha: 1)
            NSGradient(starting: back, ending: end)!.draw(in: page, angle: 23)
        } else { back.setFill(); page.fill() }
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ color: NSColor, _ point: CGFloat = 14) {
            (string as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: [
                .font: NSFont.systemFont(ofSize: point, weight: .medium), .foregroundColor: color])
        }
        func block(_ box: CGRect, _ color: NSColor, radius: CGFloat = 9, gradient: Bool = false) {
            let path = NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius)
            if gradient {
                NSGradient(starting: blue, ending: NSColor(srgbRed: 0.49, green: 0.23, blue: 0.92, alpha: 1))!.draw(in: path, angle: -35)
            } else { color.setFill(); path.fill() }
        }
        text("上一条   /   08:25", 22, 4, ink.withAlphaComponent(0.65), 12)
        text("下一条   /   09:00", 22, 188, ink.withAlphaComponent(0.65), 12)
        let shift = CGFloat(variant)
        var goal: CGRect?
        var selection = CGRect(x: 25, y: 26, width: 388, height: 152)
        switch number {
        case 0...7:
            let box = CGRect(x: 57 + 8 * shift, y: 64 + shift, width: 248 - 3 * shift, height: 52 + 3 * shift)
            block(box, paper, radius: 8 + shift, gradient: variant >= 4)
            text(variant % 3 == 0 ? "收到。下周一见！" : "See you at the studio", box.minX + 18, box.midY - 10,
                 variant >= 4 ? .white : ink, 15)
            goal = box; selection = box.insetBy(dx: -24, dy: -22).offsetBy(dx: 3, dy: -4)
        case 8...15:
            let box = CGRect(x: 42 + shift, y: 38 + shift, width: 336 - 2 * shift, height: 122 - shift)
            block(box, paper, radius: 4 + shift, gradient: variant == 4)
            let fg = variant == 4 ? NSColor.white : ink
            text("建筑与光", box.minX + 20, box.minY + 20, fg, 19)
            text("Edition 07     /     Detail study", box.minX + 20, box.minY + 62, fg.withAlphaComponent(0.8))
            block(CGRect(x: box.maxX - 80, y: box.minY + 18, width: 58, height: 70), blue, gradient: true)
            goal = box
        case 16...23:
            let box = CGRect(x: 147 + shift, y: 80 - shift, width: 128 + shift, height: 36 + shift)
            block(box, variant < 3 ? paper : blue, radius: variant >= 5 ? box.height / 2 : 8, gradient: variant == 4)
            text("完成并保存", box.minX + 30, box.midY - 9, variant < 3 ? ink : .white, 13)
            goal = box; selection = box.insetBy(dx: -16, dy: -14).offsetBy(dx: 2, dy: -2)
        case 24, 25:
            for i in 0...1 {
                let box = CGRect(x: 62, y: 37 + 70 * i, width: 311, height: 57)
                block(box, paper); text(i == 0 ? "第一个目标" : "邻近内容", 85, box.midY - 9, ink)
            }
        case 26:
            block(CGRect(x: 35, y: 60, width: 160, height: 76), blue)
            block(CGRect(x: 201, y: 60, width: 170, height: 76), blue)
        case 27, 28:
            block(CGRect(x: number == 27 ? 16 : 139, y: 56, width: 280, height: 72), paper)
        case 29:
            block(CGRect(x: 117, y: 52, width: 214, height: 100), NSColor(white: 0.15, alpha: 1))
        case 30:
            text("文字没有独立的背景边界", 117, 73, ink, 16)
        case 31:
            block(CGRect(x: 72, y: 58, width: 270, height: 92), paper)
            block(CGRect(x: 272, y: 41, width: 113, height: 57), blue)
        case 32:
            block(CGRect(x: 62, y: 45, width: 242, height: 97), paper)
            text("邻近文字", 313, 75, ink)
        case 33:
            ink.setFill(); NSBezierPath(ovalIn: CGRect(x: 155, y: 45, width: 110, height: 110)).fill()
        case 34:
            block(CGRect(x: 38, y: 54, width: 345, height: 86), paper)
            back.setFill(); CGRect(x: 192, y: 22, width: 25, height: 186).fill()
        default: break
        }
        guard let image = ctx.makeImage() else { throw Failure("贴合样例为空") }
        return (try FrozenFrame(image: image, pointSize: size), selection, goal)
    }
}
