import AppKit
import CaptureCore

enum ClipboardService {
    struct Encoded { let png: Data; let tiff: Data? }
    static func encode(_ image: CGImage) throws -> Encoded {
        // Encode first: a failed render/encode must not erase the previous clipboard.
        let png = try StyleCompositor.encode(image)
        let rep = NSBitmapImageRep(cgImage: image)
        let tiff = rep.representation(using: .tiff, properties: [.compressionMethod: NSNumber(value: NSBitmapImageRep.TIFFCompression.lzw.rawValue)])
        return Encoded(png:png,tiff:tiff)
    }
    @MainActor static func write(_ image:CGImage,to pasteboard:NSPasteboard = .general) throws {
        try write(encode(image),to:pasteboard)
    }
    @MainActor static func write(_ payload:Encoded,to pasteboard:NSPasteboard) throws {
        let item = NSPasteboardItem()
        guard item.setData(payload.png, forType: .png) else { throw CaptureFailure.clipboard }
        if let tiff=payload.tiff { item.setData(tiff, forType: .tiff) }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw CaptureFailure.clipboard }
    }
}
