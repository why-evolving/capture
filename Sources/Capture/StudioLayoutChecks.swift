import AppKit
import SwiftUI
import CaptureCore

/// Exercise actual AppKit frames and rendered pixels, independent of SwiftUI's alignment guides.
@MainActor enum StudioLayoutChecks {
    typealias Failure = DeveloperChecks.CheckFailure

    static func run(app: AppController, directory: URL) async throws -> [String] {
        let fixture = HStack(spacing: 12) {
            CaptureChoice("格式", selection: .constant(0), options: [(0, "视频 MP4"), (1, "GIF")]).frame(width: 128)
            CaptureSegments("模式", selection: .constant(0), options: [(0, "区域"), (1, "全屏")]).frame(width: 156)
            Button {} label: { Text("开始").frame(maxWidth: .infinity) }
                .buttonStyle(CaptureActionStyle(primary: true)).frame(width: 100)
        }.padding(16).background(Color.white)

        var geometry: [String: [CGRect]] = [:]
        try await inspect(fixture, size: CGSize(width: 440, height: 64)) { host in
            guard let popup = descendants(host).compactMap({ $0 as? CapturePopup }).first else {
                throw Failure("共享下拉框未挂载")
            }
            let frame = popup.convert(popup.bounds, to: host)
            guard frame == CGRect(x: 16, y: 16, width: 128, height: 32),
                  popup.visibleRect.contains(popup.bounds),
                  host.hitTest(CGPoint(x: 18, y: 32)) === popup,
                  host.hitTest(CGPoint(x: 142, y: 32)) === popup else {
                throw Failure("下拉框边缘、命中区或可见区域错位：\(frame) \(popup.visibleRect)")
            }
            geometry["popup"] = [frame]
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure("控件渲染为空") }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: directory.appendingPathComponent("studio-row.png"))
            let scale = CGFloat(bitmap.pixelsHigh) / host.bounds.height
            func rows(x: Range<Int>, test: (NSColor) -> Bool) -> [Int] {
                (0..<bitmap.pixelsHigh).filter { y in
                    let range = Int(CGFloat(x.lowerBound)*scale)..<Int(CGFloat(x.upperBound)*scale)
                    return range.contains { col in
                        guard let color = bitmap.colorAt(x: col, y: y)?.usingColorSpace(.sRGB) else { return false }
                        return test(color)
                    }
                }
            }
            let blue = rows(x: 340..<343) { $0.blueComponent > $0.redComponent + 0.25 }
            guard let first = blue.first, let last = blue.last,
                  abs(CGFloat(first) / scale - frame.minY) <= 0.5,
                  abs(CGFloat(last+1) / scale - frame.maxY) <= 0.5 else {
                throw Failure("主按钮边缘未与下拉框对齐")
            }
            for column in [24..<112, 166..<229, 240..<301, 353..<394] {
                let ink = rows(x: column) { color in
                    column.lowerBound > 320 ? color.redComponent > 0.8 : color.greenComponent < 0.55
                }.filter { blue.contains($0) }
                guard let start = ink.first, let end = ink.last,
                      abs(CGFloat(start + end + 1) / (2 * scale) - frame.midY) <= 1.5 else {
                    throw Failure("文字偏离控件中线：\(column) 行 \(ink)")
                }
            }
        }

        for width in [520, 580] {
            try await inspect(SettingsView(store: app.store, app: app), size: CGSize(width: width, height: 720)) { host in
                let fields = descendants(host).compactMap { $0 as? RecorderView }
                let frames = fields.map { $0.convert($0.bounds, to: host) }.sorted { $0.minY < $1.minY }
                guard frames.count == 2, fields.allSatisfy({ $0.visibleRect.contains($0.bounds) }),
                      frames[0].size == CGSize(width: 168, height: 32), frames[0].size == frames[1].size,
                      frames[0].minX == frames[1].minX, frames[1].minY - frames[0].maxY == 12 else {
                    throw Failure("快捷键输入框错列或被裁切：\(frames)")
                }
                geometry["shortcuts-\(width)"] = frames
            }
        }
        try JSONEncoder().encode(geometry).write(to: directory.appendingPathComponent("studio-geometry.json"))

        var preferences = app.store.preferences
        preferences.shortcut = .defaultRecording
        let recording = RecordingOptions.defaults(captureShortcut: preferences.shortcut)
        preferences.recording = recording
        let shortcut = recording.shortcut.display
        let results = GuideEntry.results(for: preferences, topic: .editing, query: " gif ")
        guard !results.isEmpty, results.contains(where: { $0.keys == shortcut }),
              GuideEntry.results(for: preferences, topic: .capture, query: "   ").allSatisfy({ $0.topic == .capture }),
              GuideEntry.results(for: preferences, topic: .recording, query: "no-such-feature").isEmpty else {
            throw Failure("帮助检索遗漏跨主题结果、当前快捷键或空状态")
        }
        return ["studio-row-ink-and-hit-targets", "studio-shortcut-columns", "studio-guide-search"]
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private static func inspect<V: View>(_ view: V, size: CGSize, check: (NSView) throws -> Void) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .light))
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.close() }
        try await Task.sleep(for: .milliseconds(160))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try check(host)
    }
}
