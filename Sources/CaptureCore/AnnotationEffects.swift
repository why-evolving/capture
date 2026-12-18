import CoreGraphics
import CoreImage
import CoreText
import Foundation

extension Annotation {
    /// Mask geometry is always in top-left source pixels. Both the AppKit
    /// overlay and the flipped export renderer clip to this exact same path.
    public func maskPath(in size: CGSize) -> CGPath {
        guard isBrush, let points, let first = points.first else {
            return CGPath(rect: bounds.pixels(in: size).integral, transform: nil)
        }
        func location(_ p: UnitPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        let path = CGMutablePath()
        path.move(to: location(first))
        if points.dropFirst().allSatisfy({ $0 == first }) {
            let p = location(first)
            return CGPath(ellipseIn: CGRect(x: p.x - lineWidth/2, y: p.y - lineWidth/2,
                                           width: lineWidth, height: lineWidth), transform: nil)
        }
        for point in points.dropFirst() { path.addLine(to: location(point)) }
        return path.copy(strokingWithWidth: lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 1)
    }

    func maskClip(in context: CGContext, size: CGSize) {
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.addPath(maskPath(in: size))
        context.clip()
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: 0, y: -size.height)
    }

    /// Keep the pin fixed while the label changes sides. In a rotated document
    /// the local x axis can correspond to either source axis.
    @discardableResult public mutating func flipCallout(in area: UnitRect) -> Bool {
        guard kind == .callout else { return false }
        let b = bounds
        let turns = textQuarterTurns
        var sign = labelOnLeft == true ? 1.0 : -1.0
        if textFlipHorizontal { sign *= -1 }
        let dx = [1.0, 0, -1, 0][turns] * sign * b.width
        let dy = [0.0, -1, 0, 1][turns] * sign * b.height
        guard b.x + dx >= area.x - 1e-6, b.x + dx + b.width <= area.x + area.width + 1e-6,
              b.y + dy >= area.y - 1e-6, b.y + dy + b.height <= area.y + area.height + 1e-6 else { return false }
        move(dx: dx, dy: dy)
        labelOnLeft = labelOnLeft != true
        return true
    }
}

extension EditedImageRenderer {
    private static let filterContext = CIContext(options: [.cacheIntermediates: false])
    public static func blurred(_ source: CGImage, radius: Double) throws -> CGImage {
        try Task.checkCancellation()
        guard [6, 12, 24].contains(radius) else { throw CaptureFailure.invalidImage }
        let image = CIImage(cgImage: source)
        let effect = image.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: image.extent)
        guard let output = filterContext.createCGImage(effect, from: image.extent) else { throw CaptureFailure.encoding }
        try Task.checkCancellation()
        return output
    }

    /// Work in the same local axes as ordinary text so that a label created
    /// after rotation is upright in the editor, on disk and when shared.
    static func drawText(_ mark: Annotation, in context: CGContext, rect: CGRect, font: CGFloat) {
        let width = mark.textQuarterTurns % 2 == 0 ? rect.width : rect.height
        let height = mark.textQuarterTurns % 2 == 0 ? rect.height : rect.width
        context.translateBy(x: rect.midX, y: rect.midY)
        context.rotate(by: Double(mark.textQuarterTurns) * .pi / 2)
        context.scaleBy(x: mark.textFlipHorizontal ? -1 : 1, y: mark.textFlipVertical ? -1 : 1)
        var box = CGRect(x: -width / 2, y: -height / 2, width: max(width, font * 3), height: max(height, font * 1.5))
        var ink = mark.color.cgColor
        if mark.kind == .watermark { context.setAlpha(mark.effectiveOpacity) }
        if mark.kind == .callout {
            let left = mark.labelOnLeft == true, gutter = min(font * 1.65, box.width / 3)
            let pin = CGPoint(x: left ? box.maxX : box.minX, y: box.midY)
            let join = CGPoint(x: pin.x + (left ? -gutter : gutter), y: pin.y)
            context.setLineWidth(max(2, font * 0.12))
            context.move(to: pin); context.addLine(to: join); context.strokePath()
            let radius = max(3, font * 0.23)
            context.fillEllipse(in: CGRect(x: pin.x - radius, y: pin.y - radius, width: radius*2, height: radius*2))
            box.origin.x += left ? 0 : gutter
            box.size.width -= gutter
            let r = min(font * 0.46, box.height / 2)
            context.addPath(CGPath(roundedRect: box, cornerWidth: r, cornerHeight: r, transform: nil))
            context.fillPath()
            box = box.insetBy(dx: font*0.5, dy: font*0.2)
            func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            let luma = linear(mark.color.red)*0.2126 + linear(mark.color.green)*0.7152 + linear(mark.color.blue)*0.0722
            ink = CGColor(gray: luma > 0.179 ? 0 : 1, alpha: 1)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(.emphasizedSystem, font, nil)!,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink
        ]
        let attributed = NSAttributedString(string: mark.text, attributes: attributes)
        if mark.kind == .callout, mark.text.rangeOfCharacter(from: .newlines) == nil {
            // A one-line callout is a badge, not a paragraph. Align the actual
            // painted glyphs; a top-aligned line box shifts CJK text up and left.
            let line = CTLineCreateWithAttributedString(attributed)
            let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            if !glyphs.isEmpty, glyphs.width <= box.width, glyphs.height <= box.height {
                context.textPosition = CGPoint(x: box.midX - glyphs.midX, y: box.midY - glyphs.midY)
                CTLineDraw(line, context)
                return
            }
        }
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        CTFrameDraw(CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: box, transform: nil), nil), context)
    }
}
