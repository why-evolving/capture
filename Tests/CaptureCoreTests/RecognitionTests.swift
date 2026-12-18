import Testing
import CoreGraphics
@testable import CaptureCore

private func whitePage() throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: 401, height: 309, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 401, height: 309))
    return try #require(context.makeImage())
}

@Test func recognitionMasksMatchDeliveredPixels() throws {
    let source = try whitePage()
    let size = CGSize(width: 401, height: 309)
    let box = UnitRect(x: 0.02, y: 0.58, width: 0.21, height: 0.23)
    let expanded = box.paddedForRedaction(code: true)
    #expect(expanded.x < box.x && expanded.width > box.width && expanded.height > box.height)
    #expect(UnitRect().paddedForRedaction(code: true) == UnitRect())
    for angle in 0...3 {
        for flip in 0..<4 {
            var edits = ImageEdits()
            edits.quarterTurns = angle
            edits.flipHorizontal = flip & 1 != 0; edits.flipVertical = flip & 2 != 0
            edits.crop = UnitRect(x: 0.031, y: 0.127, width: 0.864, height: 0.756)
            let mapping = RecognitionGeometry(source: size, edits: edits)
            #expect(!mapping.touchesMask(expanded))
            edits.annotations = [mapping.redaction(expanded)]
            let applied = RecognitionGeometry(source: size, edits: edits)
            #expect(applied.touchesMask(box))
            #expect(!applied.touchesMask(UnitRect(x: 0.54, y: 0.41, width: 0.18, height: 0.14)))
            let result = try EditedImageRenderer.render(source, edits: edits)
            let target = box.pixels(in: CGSize(width: result.width, height: result.height)).integral
            let bytes = try #require(result.dataProvider?.data)
            let pixels = try #require(CFDataGetBytePtr(bytes))
            var fullyCovered = true
            for y in Int(target.minY)..<Int(target.maxY) {
                for x in Int(target.minX)..<Int(target.maxX) {
                    let i = y * result.bytesPerRow + x * 4
                    if pixels[i + 1] >= 32 { fullyCovered = false }
                }
            }
            #expect(fullyCovered)
            #expect(pixels[1] > 240)
        }
    }
}

@Test func recognitionBrushAndRebasedSelections() throws {
    let source = try whitePage()
    let size = CGSize(width: 401, height: 309)
    let frame = try FrozenFrame(image: source, pointSize: CGSize(width: 200.5, height: 154.5))
    let box = UnitRect(x: 0.48, y: 0.43, width: 0.08, height: 0.08)
    var edits = ImageEdits()
    var brush = Annotation(kind: .pixelate, start: UnitPoint(0, 0), end: UnitPoint(1, 0.9), lineWidth: 14)
    brush.points = [brush.start, brush.end]
    edits.annotations = [brush]
    let geometry = RecognitionGeometry(source: size, edits: edits)
    #expect(geometry.touchesMask(box))
    #expect(!geometry.touchesMask(UnitRect(x: 0.15, y: 0.63, width: 0.12, height: 0.11)))
    let crop = CGRect(x: 26.25, y: 11.5, width: 133.5, height: 103.25)
    let mask = try #require(frame.recognitionMask(box, in: crop))
    let rebased = try #require(frame.edits(for: crop, marks: [mask]).annotations.first)
    #expect(abs(rebased.bounds.x - box.x) < 1e-7 && abs(rebased.bounds.height - box.height) < 1e-7)
    #expect(frame.recognitionMask(UnitRect(x: -.infinity), in: crop) == nil)
}
