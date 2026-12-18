import AppKit
import CaptureCore

@MainActor enum ScrollingLiveChecks {
    // Each 20 pt row has a five-bit index that can be read at every scanline.
    // The right-hand trace provides non-repeating texture for overlap matching.
    private final class Page: NSView {
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
            for row in 0..<26 {
                for bit in 0..<5 where row & (1 << bit) != 0 {
                    NSColor(srgbRed: 0.12, green: 0.23, blue: 0.48, alpha: 1).setFill()
                    CGRect(x: 12 + bit * 16, y: row * 20, width: 12, height: 20).fill()
                }
                let label = String(format: "Capture   /   %02d", row + 1) as NSString
                label.draw(at: CGPoint(x: 124, y: row * 20 + 2), withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.black
                ])
            }
            NSColor(srgbRed: 0.2, green: 0.35, blue: 0.9, alpha: 1).setFill()
            for y in 0..<520 {
                CGRect(x: 268, y: y, width: 16 + (y * y + 19 * y) % 107, height: 1).fill()
            }
        }
    }

    static func run(directory: URL) async throws {
        let viewport = CGRect(x: 0, y: 0, width: 400, height: 280)
        let window = NSWindow(contentRect: viewport, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.hasShadow = false
        let scroll = NSScrollView(frame: viewport)
        scroll.documentView = Page(frame: CGRect(x: 0, y: 0, width: 400, height: 520))
        window.contentView = scroll
        window.center()
        window.orderFrontRegardless()
        defer { window.close() }
        guard let screen = window.screen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { throw DeveloperChecks.CheckFailure("未找到滚动示例窗口的显示器") }
        let scale = window.backingScaleFactor
        let selection = ScreenSelection(displayID: number.uint32Value, rectangle: CGRect(
            x: window.frame.minX - screen.frame.minX, y: screen.frame.maxY - window.frame.maxY,
            width: viewport.width, height: viewport.height), scale: scale, screen: screen)
        let controller = ScrollingCaptureController()
        defer { controller.cancel() }
        var result: CGImage?
        var captures = 0
        // Capture the first position twice: a stationary page must not append anything.
        let positions: [CGFloat] = [0, 0, 120, 240]
        controller.begin(selection: selection, nextFrame: {
            let y = positions[min(captures, positions.count - 1)]
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(180))
            guard scroll.contentView.bounds.minY == y else {
                throw DeveloperChecks.CheckFailure("自有页面未滚动至预期位置")
            }
            // captureSample is restricted to the given desktopIndependentWindow.
            let frame = try await ScreenCaptureService.captureSample(
                windowID: CGWindowID(window.windowNumber), size: viewport.size, scale: scale)
            captures += 1
            return frame
        }) { result = $0 }
        for _ in 0..<500 {
            if captures >= positions.count && controller.frames >= 3 || controller.status.hasPrefix("已暂停") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard captures >= positions.count, controller.frames == 3, controller.preview != nil else {
            throw DeveloperChecks.CheckFailure("实时滚动拼接仅收到 \(controller.frames) 帧：\(controller.status)")
        }
        controller.finish()
        guard let image = result, image.width == 400 * Int(scale), image.height == 520 * Int(scale) else {
            throw DeveloperChecks.CheckFailure("实时滚动成品尺寸错误：\(result?.width ?? 0) × \(result?.height ?? 0)")
        }
        try await verify(image, scale: scale, file: directory.appendingPathComponent("scroll-live.png"))

        // Start in the middle, let the same workflow advance the owned page
        // to the bottom, then roll through the existing content to the top.
        var position: CGFloat = 120
        var readings: [Int] = [], steps = 0
        let driver = ScrollDriver(unavailable: { nil }, step: {
            position = min(240, position + 120)
            steps += 1
            return true
        })
        result = nil
        controller.begin(selection: selection, driver: driver, nextFrame: {
            let y = position
            scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            window.displayIfNeeded()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(120))
            guard scroll.contentView.bounds.minY == y else {
                throw DeveloperChecks.CheckFailure("双向长截图示例滚动位置错误")
            }
            let frame = try await ScreenCaptureService.captureSample(
                windowID: CGWindowID(window.windowNumber), size: viewport.size, scale: scale)
            readings.append(Int(y))
            return frame
        }) { result = $0 }
        try await wait("双向拼接首帧") { controller.frames == 1 }
        guard steps == 0 else { throw DeveloperChecks.CheckFailure("未点击就开始下滚") }
        controller.performAction()
        try await wait("未向下接到示例页末尾") { controller.frames == 2 && controller.phase == .automatic }
        try await ScrollStudioChecks.snapshot(controller, state: "running", directory: directory)
        try await wait("页面静止后未自动停止下滚") { controller.phase == .manual }
        guard steps == 4, controller.frames == 2 else { throw DeveloperChecks.CheckFailure("自动滚动步数异常") }
        position = 120
        try await wait("未回到长图的已截部分") { readings.last == 120 }
        position = 0
        try await wait("向上补图失败") { controller.frames == 3 }
        controller.finish()
        guard let full = result, full.width == image.width, full.height == image.height, steps == 4 else {
            throw DeveloperChecks.CheckFailure("双向拼接重复/遗漏内容或自动滚动未停止")
        }
        try await verify(full, scale: scale, file: directory.appendingPathComponent("scroll-bidirectional.png"))
        try await ScrollStudioChecks.run(selection: selection, source: full, steps: steps,
                                         positions: readings, directory: directory)
    }

    static func wait(_ message: String, until condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw DeveloperChecks.CheckFailure(message)
    }

    static func verify(_ image: CGImage, scale: CGFloat, file: URL? = nil) async throws {
        try await Task.detached {
            if let file { try StyleCompositor.encode(image).write(to: file) }
            let bitmap = NSBitmapImageRep(cgImage: image)
            for y in 0..<image.height {
                var decoded = 0
                for bit in 0..<5 {
                    let x = (18 + bit * 16) * Int(scale)
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else {
                        throw DeveloperChecks.CheckFailure("实时滚动成品像素不可读")
                    }
                    if color.redComponent < 0.5 { decoded |= 1 << bit }
                }
                guard decoded == y / (20 * Int(scale)) else {
                    throw DeveloperChecks.CheckFailure("实时滚动成品第 \(y) 像素行错位：读到编号 \(decoded)")
                }
            }
        }.value
    }
}
