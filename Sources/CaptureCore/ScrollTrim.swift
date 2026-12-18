import CoreGraphics

/// Rows removed from the already joined canvas. The full canvas stays untouched until
/// the user accepts. Preview and completion address the same integer rows, top first.
public struct ScrollTrim: Equatable, Sendable {
    public enum Edge: Sendable { case top, bottom }
    public let height: Int
    public private(set) var top = 0
    public private(set) var bottom = 0
    public var remaining: Int { height - top - bottom }
    public var changed: Bool { top != 0 || bottom != 0 }

    public init(height: Int) { self.height = max(0, height) }
    public func maximum(_ edge: Edge) -> Int {
        max(0, height - min(height, 16) - (edge == .top ? bottom : top))
    }
    public mutating func set(_ edge: Edge, rows: Int) {
        guard (0...maximum(edge)).contains(rows) else { return }
        if edge == .top { top = rows } else { bottom = rows }
    }
    public func image(_ source: CGImage, edge: Edge? = nil, rows: Int = 0) throws -> CGImage {
        try Task.checkCancellation()
        guard source.height == height, remaining > 0, edge == nil || rows > 0 else { throw CaptureFailure.invalidImage }
        if edge == nil && !changed { return source }
        let length = edge == nil ? remaining : min(remaining, rows)
        let y = edge == .bottom ? height - bottom - length : top
        guard let slice = source.cropping(to: CGRect(x: 0, y: y, width: source.width, height: length)) else {
            throw CaptureFailure.invalidImage
        }
        return slice
    }
}
