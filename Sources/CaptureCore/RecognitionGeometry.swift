import CoreGraphics

/// Recognition sees the final, rotated crop, but a redaction belongs to the immutable source.
/// Use the same integral crop and mask paths as EditedImageRenderer, even for fractional crops.
public struct RecognitionGeometry: Sendable {
    private let size: CGSize
    private var transform: ImageEdits
    public init(source: CGSize, edits: ImageEdits) {
        size = source
        transform = edits
        let crop = edits.crop.pixels(in: source).integral.intersection(CGRect(origin: .zero, size: source))
        transform.crop = UnitRect(x: crop.minX / source.width, y: crop.minY / source.height,
                                  width: crop.width / source.width, height: crop.height / source.height)
    }

    public func redaction(_ region: UnitRect) -> Annotation {
        let start = transform.originalPoint(UnitPoint(region.x, region.y)).clamped
        let end = transform.originalPoint(UnitPoint(region.x + region.width, region.y + region.height)).clamped
        return Annotation(kind: .redact, start: start, end: end)
    }

    /// Test the full code footprint, not just its centre. QR error correction can recover a
    /// payload even from an image where part of the symbol has already been painted black.
    public func touchesMask(_ region: UnitRect) -> Bool {
        guard transform.containsMasks else { return false }
        let box = redaction(region).bounds.pixels(in: size).integral.insetBy(dx: -1, dy: -1)
        return transform.annotations.contains { mark in
            guard mark.kind.isMask else { return false }
            if !mark.isBrush { return mark.bounds.pixels(in: size).integral.intersects(box) }
            let path = mark.maskPath(in: size)
            return path.boundingBoxOfPath.intersects(box) && path.intersects(CGPath(rect: box, transform: nil), using: .winding)
        }
    }
}

extension UnitRect {
    /// Bound the quiet margin to the visible crop. Manual masks use the exact drawn rectangle.
    public func paddedForRedaction(code: Bool) -> UnitRect {
        let dx = code ? width * 0.085 : min(0.004, width * 0.08)
        let dy = code ? height * 0.085 : min(0.005, height * 0.13)
        return UnitRect(UnitPoint(x - dx, y - dy).clamped, UnitPoint(x + width + dx, y + height + dy).clamped)
    }
}

extension FrozenFrame {
    public func recognitionMask(_ region: UnitRect, in selection: CGRect) -> Annotation? {
        let pixels = CGSize(width: image.width, height: image.height)
        let crop = SelectionGeometry.pixelRectangle(for: selection, backingScale: scale)
            .intersection(CGRect(origin: .zero, size: pixels))
        guard region.isValid, !crop.isNull, !crop.isEmpty else { return nil }
        let target = region.pixels(in: crop.size).offsetBy(dx: crop.minX, dy: crop.minY)
        return Annotation(kind: .redact,
                          start: UnitPoint(target.minX / pixels.width, target.minY / pixels.height).clamped,
                          end: UnitPoint(target.maxX / pixels.width, target.maxY / pixels.height).clamped)
    }
}
