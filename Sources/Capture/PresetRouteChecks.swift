import AppKit
import CaptureCore

extension AfterFlowChecks {
    /// Drive the actual mode dispatcher. Never use the live full screen, window or scroll source:
    /// both the selection layer and every subsequent frame come from the same generated desktop.
    static func presetRoutes(_ desktop: ScreenCaptureService.FrozenDesktop, directory: URL) async throws -> [String] {
        let board = NSPasteboard.withUniqueName()
        let scratch = directory.appendingPathComponent("preset-routes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch); board.releaseGlobally() }
        let store = AppStore(url: scratch.appendingPathComponent("settings.json"))
        store.update { $0.showThumbnail = false }
        let app = AppController(store: store, clipboard: board, libraryDirectory: scratch.appendingPathComponent("library"),
                                recordingDirectory: scratch.appendingPathComponent("media"))
        defer { app.stop() }
        app.selectionContext = { desktop }
        let region = CGRect(x: 125, y: 123, width: 451, height: 283)
        let dark = StylePreset.builtIns[2], salt = StylePreset.builtIns[3]
        let placeholder = StylePreset.builtIns[0]
        var rows = [[String: Any]]()

        func openSelection(_ mode: CaptureMode) async throws -> SelectionView {
            app.beginCapture(mode)
            func view() -> SelectionView? {
                NSApp.windows.lazy.compactMap { $0.contentView as? SelectionView }.first {
                    $0.window?.isVisible == true && $0.frozenFrame?.image === desktop.frames[$0.displayIDForChecks]?.image &&
                    (mode != .window || $0.windows.contains { $0.id == 900001 })
                }
            }
            try await waitFor("读取合成桌面的选区") { view() != nil }
            guard let panel = view(), let frame = panel.frozenFrame, desktop.frames[panel.displayIDForChecks]?.image === frame.image else {
                throw Failure("未在合成画面上框选")
            }
            if mode == .window {
                guard let target = panel.windows.first(where: { $0.id == 900001 }) else { throw Failure("缺少示例窗口") }
                panel.restoreRecordingSelection(target.frame, windowID: target.id)
            } else { panel.restoreRecordingSelection(region, windowID: nil) }
            return panel
        }
        @discardableResult
        func verify(_ name: String, _ preset: StylePreset, before: Int) async throws -> CaptureDocument {
            try await waitFor(name + "交付") { !app.busy }
            guard board.changeCount != before, let png = board.data(forType: .png),
                  let doc = app.lastDocument, doc.selectedPresetID == preset.id, doc.useStyle else {
                throw Failure(name + "未使用已记住的预设")
            }
            let source = doc.original
            let pixels = try await Task.detached(priority: .userInitiated) {
                let reference = try StyleCompositor.render(source, style: preset.style)
                guard try StyleCompositor.encode(reference) == png else { throw Failure(name + "实际 PNG 与指定预设不符") }
                return [reference.width, reference.height]
            }.value
            rows.append(["mode": name, "preset": preset.id, "pixels": pixels, "pngMatchesReference": true])
            return doc
        }

        var version = board.changeCount
        let initial = try await openSelection(.area)
        initial.confirmSelection()
        let first = try await verify("area", placeholder, before: version)
        try require(app.applyPreset(dark, to: first), "新截图不能应用样式")
        version = board.changeCount
        let cancel = try await openSelection(.area)
        guard let styles = cancel.toolbar.styles.menu,
              let index = styles.items.firstIndex(where: { $0.title == salt.name }) else { throw Failure("找不到临时选择") }
        styles.performActionForItem(at: index)
        try require(cancel.outputAppearance?.presetID == salt.id && cancel.outputAppearance?.choice != nil,
                    "选区菜单未传递样式身份")
        cancel.cancelSelection()
        try await waitFor("取消本次选区") { !app.busy }
        try require(store.defaultPreset == dark && board.changeCount == version, "取消选区改变了下一次或剪贴板")
        app.beginCapture(.previous)
        let repeated = try await verify("previous", dark, before: version)
        try require(repeated.original.width == first.original.width && repeated.original.height == first.original.height,
                    "重复时丢失区域尺寸")

        version = board.changeCount
        let window = try await openSelection(.window)
        try require(window.windowMode && window.outputAppearance?.presetID == dark.id, "窗口选区未沿用上次选择")
        window.confirmSelection()
        try await verify("window", dark, before: version)

        version = board.changeCount
        app.beginCapture(.fullScreen)
        try await verify("fullScreen", dark, before: version)

        version = board.changeCount
        let scroll = try await openSelection(.scrolling)
        try require(scroll.outputAppearance?.presetID == dark.id, "长截图选区未沿用上次选择")
        scroll.confirmSelection()
        try await waitFor("生成长截图首帧") { app.isScrolling && app.scrollFrameCount == 1 }
        app.finishScrollingCapture()
        try await verify("scrolling", dark, before: version)
        try require(store.defaultPreset == dark && store.preferences.defaultPresetID == placeholder.id,
                    "后续截图改写了固定默认")
        let json = try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: directory.appendingPathComponent("preset-routes.json"))
        return ["preset-area-cancel-and-repeat", "preset-window-display-scroll-png"]
    }
}

private extension SelectionView {
    var displayIDForChecks: CGDirectDisplayID {
        (window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
