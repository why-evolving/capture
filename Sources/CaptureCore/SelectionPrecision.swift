import CoreGraphics

/// All dimensions are captured pixels, not preview points or styled output sizes.
public struct CapturePixelSize: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    public var isValid: Bool {
        (3...32768).contains(width) && (3...32768).contains(height)
            && width * height <= StyleCompositor.maximumPixels
    }

    public func rectangle(at origin: CGPoint, in frame: FrozenFrame) -> CGRect? {
        let scale = frame.scale
        guard isValid, origin.x.isFinite, origin.y.isFinite, width <= frame.image.width,
              height <= frame.image.height, min(width, height) >= Int(ceil(3 * scale)) else { return nil }
        let x = min(CGFloat(frame.image.width - width), max(0, (origin.x * scale).rounded()))
        let y = min(CGFloat(frame.image.height - height), max(0, (origin.y * scale).rounded()))
        return CGRect(x: x / scale, y: y / scale, width: Double(width) / scale, height: Double(height) / scale)
    }
}

extension SelectionGeometry {
    /// Prefer an unobstructed quadrant. Never cover the sampled point, even at an edge.
    public static func loupe(at p: CGPoint, in bounds: CGRect, avoiding obstacles: [CGRect]) -> CGRect? {
        let area = bounds.insetBy(dx: 8, dy: 8)
        let w = 192.0, h = 151.0
        guard area.width >= w, area.height >= h else { return nil }
        var best: CGRect?
        var score = CGFloat.infinity
        for y in [p.y + 20, p.y - h - 20] {
            for x in [p.x + 20, p.x - w - 20] {
                let box = CGRect(x: min(area.maxX-w, max(area.minX,x)).rounded(),
                                 y: min(area.maxY-h, max(area.minY,y)).rounded(), width: w, height: h)
                guard !box.insetBy(dx: -8, dy: -8).contains(p) else { continue }
                let cost = obstacles.reduce(0.0) { sum, rect in
                    let common = rect.intersection(box)
                    return sum + common.width * common.height
                }
                if cost < score { best = box; score = cost }
            }
        }
        return best
    }
}
