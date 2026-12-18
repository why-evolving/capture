@preconcurrency import AppKit
import CaptureCore
import UniformTypeIdentifiers

@MainActor
enum LibraryFlowChecks {
    static func run(directory: URL) async throws -> [String] {
        let scratch = directory.appendingPathComponent("library-flow-" + UUID().uuidString, isDirectory: true)
        let history = scratch.appendingPathComponent("history")
        let recordings = scratch.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = AppStore(url: scratch.appendingPathComponent("settings.json"))
        var presentation = PresentationOptions(); presentation.thumbnailSeconds = 0
        store.update { $0.presentation = presentation }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let app = AppController(store: store, clipboard: board, libraryDirectory: history, recordingDirectory: recordings)
        defer { app.stop() }
        let panel = ThumbnailController()
        defer { panel.dismiss() }
        let source = SampleImage.make(width: 700, height: 438)
        let first = CaptureDocument(image: source, style: CaptureStyle(), useStyle: false)
        let second = CaptureDocument(image: source, style: CaptureStyle(), useStyle: true)
        var blur = Annotation(kind: .blur, start: UnitPoint(0.2,0.15), end: UnitPoint(0.6,0.55))
        blur.blurRadius = 12
        try require(first.addAnnotation(blur), "图库测试未应用模糊")
        first.favorite = true
        first.filename = "交互稿"; second.filename = first.filename
        app.remember(first); app.remember(second)
        await app.copy(second)
        let previous = board.changeCount
        try require(second.copyState(on: board) == .current && board.data(forType: .png) != nil, "首次复制的版本标识无效")
        panel.show(document: second, screen: NSScreen.main, app: app)
        panel.dismiss()
        let mask = Annotation(kind: .redact, start: UnitPoint(0.18,0.32), end: UnitPoint(0.72,0.50))
        try require(second.addAnnotation(mask) && second.sharingPreview == nil, "加遮挡后仍显示旧成品")
        panel.show(document: second, screen: NSScreen.main, app: app)
        try require(panel.isVisible && board.changeCount == previous && second.copyState(on: board) == .modified,
                    "恢复缩略图改写剪贴板或误报复制成功")
        for _ in 0..<80 where second.sharingPreview == nil { try await Task.sleep(for: .milliseconds(30)) }
        try require(second.sharingPreview === second.preview && second.sharingPreview != nil, "恢复后预览没有跟随编辑")
        let selected: Set<UUID> = [first.id, second.id]
        for theme in ["light","dark"] {
            try await DeveloperChecks.snapshot(ThumbnailView(document:second, app:app, onHover:{_ in}, onClose:{}),
                name:"thumbnail-modified-\(theme).png", width:326, height:270, appearance:theme == "light" ? .light : .dark, directory:directory)
            try await DeveloperChecks.snapshot(CaptureLibraryView(app:app, selection:selected), name:"library-selection-\(theme).png",
                width:660, height:420, appearance:theme == "light" ? .light : .dark, directory:directory)
        }
        guard let window = panel.panel, let navigation = panel.navigation else { throw DeveloperChecks.CheckFailure("缩略图窗口未打开") }
        func key(_ code: UInt16) throws {
            guard let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:[],
                timestamp:ProcessInfo.processInfo.systemUptime, windowNumber:window.windowNumber, context:nil,
                characters:"", charactersIgnoringModifiers:"", isARepeat:false, keyCode:code) else {
                throw DeveloperChecks.CheckFailure("无法生成缩略图测试按键")
            }
            window.sendEvent(event)
        }
        try key(124); try key(124)
        try require(navigation.index(in:app.recentDocuments, initial:second) == 1 && app.lastDocument === second,
                    "下一张越界或修改最近截图顺序")
        try key(123)
        try require(navigation.index(in:app.recentDocuments, initial:second) == 0 && board.changeCount == previous,
                    "上一张错误或切图改写剪贴板")
        try key(53)
        try require(!panel.isVisible, "缩略图 Esc 没有关闭")
        second.showOriginal = true
        await app.copy(second)
        let edited = try StyleCompositor.encode(try await second.rendered())
        try require(second.copyState(on:board) == .current && board.data(forType:.png) == edited, "重新复制没有使用编辑后成品")
        for theme in ["light","dark"] {
            try await DeveloperChecks.snapshot(ThumbnailView(document:second, app:app, onHover:{_ in}, onClose:{}),
                name:"thumbnail-copied-\(theme).png", width:326, height:270, appearance:theme == "light" ? .light : .dark, directory:directory)
        }
        board.clearContents()
        board.setString("isolated", forType:.string)
        try require(second.copyState(on:board) == .replaced, "剪贴板已覆盖仍提示已复制")
        let before = board.changeCount
        let batch = LibraryDragItem.batch(app.recentDocuments)
        try require(batch.map(\.name) == ["交互稿.png","交互稿 (2).png"], "重名拖放会覆盖上一张")
        let blurred = try StyleCompositor.encode(try await first.rendered())
        second.privacyReviewed = true
        second.undo()
        try require(second.edits.annotations.isEmpty, "测试撤销遮挡未生效")
        for (index, item) in batch.enumerated() {
            let data = try await fulfill(item, into: scratch)
            try require(data == (index == 0 ? edited : blurred), "文件承诺输出与拖动时的当前编辑图不一致")
        }
        await app.library.flush()
        try require(board.changeCount == before && !FileManager.default.fileExists(atPath:history.path),
                    "关闭自动历史后仍写入图片或拖放改变剪贴板")
        var options = HistoryOptions(); options.enabled = true
        app.library.configure(options); app.library.schedule(second)
        await app.library.flush()
        let archived = try await app.library.read(second.id)
        let plain = try EditedImageRenderer.render(source, edits: imageEdits(mask))
        try require(archived.edits.annotations.isEmpty && archived.originalPNG == (try StyleCompositor.encode(plain)),
                    "撤销后未核对的内容覆盖了历史项目")
        let archivedImage = try archived.image()
        guard let copy = app.approvedHistoryCopy(archived, image: archivedImage) else {
            throw DeveloperChecks.CheckFailure("历史复用了已有可撤销的原图")
        }
        try require(copy.id != second.id && !copy.canUndo && copy.original === archivedImage && app.lastDocument === second,
                    "历史编辑副本允许逆转已合并的标记或替换当前会话")
        let saved = app.library.savedDrag(app.library.entries)
        try require(saved.count == 1, "历史项目多选缺失")
        let historical = try await fulfill(saved[0], into: scratch)
        try require(historical == edited, "历史图片拖放未输出批准的副本")

        try await makeMedia(in: recordings)
        app.recording.refreshRecent()
        for _ in 0..<80 where app.recording.recent.count != 2 { try await Task.sleep(for:.milliseconds(30)) }
        let records = app.recording.recent
        guard let gif = records.first(where: { $0.options.isGIF && $0.completed }),
              let video = records.first(where: { !$0.options.isGIF && $0.completed }) else {
            throw DeveloperChecks.CheckFailure("合成录屏与 GIF 未进入图库")
        }
        await app.library.toggleFavorite(gif.id, among:records)
        let reloaded = LibraryStore(directory:history)
        await reloaded.loadFavorites()
        try require(reloaded.mediaFavorites == [gif.id] &&
            LibraryTab.gif.media(records,search:"gif",favorites:reloaded.mediaFavorites) == [gif] &&
            LibraryTab.video.media(records,search:"",favorites:reloaded.mediaFavorites).isEmpty &&
            LibraryTab.video.media(records,search:"mp4",favorites:nil) == [video], "视频与 GIF 筛选、收藏恢复失败")
        for theme in ["light","dark"] {
            try await DeveloperChecks.snapshot(CaptureLibraryView(app:app, tab:.gif), name:"library-media-\(theme).png",
                width:660, height:420, appearance:theme == "light" ? .light : .dark, directory:directory)
        }
        return ["thumbnail-revision-and-restore","thumbnail-navigate-and-recopy",
                "library-multi-drag-edited-png","library-media-and-favorites"]
    }

    private static func imageEdits(_ mark: Annotation) -> ImageEdits {
        var edits = ImageEdits(); edits.annotations.append(mark); return edits
    }

    /// Run the concrete AppKit file-promise delegate on its production queue, without Finder or a public pasteboard.
    private static func fulfill(_ item: LibraryDragItem, into directory: URL) async throws -> Data {
        let promise = item.promise()
        guard let delegate = promise.delegate,
              let queue = delegate.operationQueue?(for:promise), queue !== OperationQueue.main else {
            throw DeveloperChecks.CheckFailure("文件拖放没有后台写入队列")
        }
        let filename = delegate.filePromiseProvider(promise, fileNameForType: UTType.png.identifier)
        let target = directory.appendingPathComponent(filename)
        try require(filename == item.name && target.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL,
                    "拖放文件名或目标路径无效")
        return try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                delegate.filePromiseProvider(promise, writePromiseTo:target) { error in
                    if let error { continuation.resume(throwing:error) }
                    else { continuation.resume(with: Result { try Data(contentsOf: target) }) }
                }
            }
        }
    }

    private static func makeMedia(in root: URL) async throws {
        var options = RecordingOptions()
        options.computerAudio = false; options.microphone = false
        let video = try RecordingFiles.create(root:root, options:options)
        options.format = .gif
        let gif = try RecordingFiles.create(root:root, options:options)
        let writer = try RecordingWriter(url:video.url, size:CGSize(width:160,height:96), options:video.options)
        for i in 0..<30 {
            let frame = try RecordingChecks.frame(time:100+Double(i)/30, color:i < 15 ? 0 : 2)
            writer.queue.sync { writer.append(frame,source:.video) }
            try await Task.sleep(for:.milliseconds(4))
        }
        _ = try await writer.finish(at:101)
        try FileManager.default.copyItem(at:video.url, to:gif.url)
        _ = try await RecordingFiles.finish(video)
        _ = try await RecordingFiles.finish(gif)
    }
    private static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw DeveloperChecks.CheckFailure(message) }
    }
}
