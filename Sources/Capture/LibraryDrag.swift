import AppKit
import SwiftUI
import UniformTypeIdentifiers
import CaptureCore

/// One file promise per selected document. No temporary files or flattened projects
/// are created when a drag is cancelled; a serial queue bounds peak render memory.
struct LibraryDragItem: Sendable {
    let name: String
    enum Source: Sendable {
        case document(ImageDelivery)
        case history(LibraryArchive, LibraryEntry)
    }
    let source: Source

    @MainActor static func batch(_ docs: [CaptureDocument]) -> [Self] {
        var names = Set<String>()
        return docs.map { doc in
            Self(name: pngName(doc.filename, used: &names), source: .document(doc.delivery()))
        }
    }

    static func batch(_ entries: [LibraryEntry], archive: LibraryArchive) -> [Self] {
        var names = Set<String>()
        return entries.map { entry in
            Self(name: pngName(entry.name, used: &names), source: .history(archive, entry))
        }
    }

    static func pngName(_ name: String, used: inout Set<String>) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let clean = name.components(separatedBy: invalid).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        var base = ""
        for c in clean {
            guard base.utf8.count + c.utf8.count <= 196 else { break }
            base.append(c)
        }
        if base.isEmpty { base = "Capture" }
        var result = base + ".png"
        var number = 2
        while !used.insert(result.precomposedStringWithCanonicalMapping.lowercased()).inserted {
            result = base + " (\(number)).png"
            number += 1
        }
        return result
    }

    func png() throws -> Data {
        let snapshot: ImageDelivery
        switch source {
        case .document(let current): snapshot = current
        case .history(let archive, let entry):
            let project = try archive.read(entry.id)
            guard project.modifiedAt == entry.modifiedAt else {
                throw CaptureFailure.persistence("历史项目已更新，请重新拖出。")
            }
            snapshot = ImageDelivery(image: try project.image(), edits: project.edits,
                                     style: project.useStyle ? project.style : nil, scale: project.scale)
        }
        return try StyleCompositor.encode(snapshot.rendered())
    }
    @MainActor func promise() -> NSFilePromiseProvider {
        let delegate = LibraryPromise(item: self)
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: delegate)
        provider.userInfo = delegate  // delegate itself is weak
        return provider
    }
}

private final class LibraryPromise: NSObject, NSFilePromiseProviderDelegate {
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let item: LibraryDragItem
    init(item: LibraryDragItem) { self.item = item }
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { item.name }
    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.queue }
    nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL,
                                         completionHandler: @escaping (Error?) -> Void) {
        do {
            guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
            try item.png().write(to: url, options: .withoutOverwriting)
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
}

struct LibraryDragSurface: NSViewRepresentable {
    let content: () -> [LibraryDragItem]
    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) { view.content = content }

    final class Source: NSView, NSDraggingSource {
        var content: (() -> [LibraryDragItem])?
        private var anchor: NSEvent?
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { anchor = event }
        override func mouseUp(with event: NSEvent) { anchor = nil }
        override func mouseDragged(with event: NSEvent) {
            guard let start = anchor else { return }
            let delta = event.locationInWindow
            guard hypot(delta.x-start.locationInWindow.x, delta.y-start.locationInWindow.y) >= 3,
                  let batch = content?(), !batch.isEmpty else { return }
            anchor = nil
            let point = convert(start.locationInWindow, from: nil)
            let size = CGSize(width: 90, height: 36)
            let label = "\(batch.count) 张 PNG"
            let icon = NSImage(size: size, flipped: false) { box in
                CaptureTheme.accentNS.setFill()
                NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10).fill()
                let style: [NSAttributedString.Key: Any] = [.foregroundColor:NSColor.white, .font:NSFont.systemFont(ofSize: 13, weight:.semibold)]
                let textSize = (label as NSString).size(withAttributes: style)
                (label as NSString).draw(at: CGPoint(x: box.midX-textSize.width/2, y: box.midY-textSize.height/2), withAttributes: style)
                return true
            }
            let items = batch.map { entry -> NSDraggingItem in
                let item = NSDraggingItem(pasteboardWriter: entry.promise())
                item.setDraggingFrame(CGRect(origin: CGPoint(x:point.x-14, y:point.y-18), size:size), contents: icon)
                return item
            }
            let session = beginDraggingSession(with: items, event: start, source: self)
            session.draggingFormation = .none
            session.animatesToStartingPositionsOnCancelOrFail = true
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
