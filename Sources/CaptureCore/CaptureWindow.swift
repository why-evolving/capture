import CoreGraphics

/// Frozen window metadata, in front-to-back order. Never persisted with the image.
public struct CaptureWindow: Equatable, Sendable {
    public let id: CGWindowID
    public let title: String
    public let frame: CGRect

    public init(id: CGWindowID, title: String, frame: CGRect) {
        self.id = id
        self.title = title
        self.frame = frame
    }

    /// Both input rectangles are in global top-left points. Return only the
    /// pixels available in this display's frame, not the whole spanning window.
    public func visiblePart(on display: CGRect) -> Self? {
        let region = frame.intersection(display)
        guard !region.isNull, region.width >= 3, region.height >= 3 else { return nil }
        return Self(id: id, title: title, frame: region.offsetBy(dx: -display.minX, dy: -display.minY))
    }

    public static func hit(_ point: CGPoint, in windows: [Self]) -> Self? {
        // Sorting by area would pick small windows behind an opaque front window.
        windows.first { $0.frame.contains(point) }
    }

    /// Once the pointer leaves this slop region the gesture stays a manual
    /// selection, even if the user drags back to the original pixel.
    public static func beginsDrag(from start: CGPoint, to point: CGPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) >= 3
    }
}
