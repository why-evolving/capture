import CoreGraphics

public enum SelectionHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    public func point(in rect: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .top: return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }
}

extension SelectionGeometry {
    public static func moved(_ rect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        let rect = rect.intersection(bounds)
        guard !rect.isNull, !rect.isEmpty else { return .zero }
        return CGRect(x: min(max(rect.minX + delta.width, bounds.minX), bounds.maxX - rect.width),
                      y: min(max(rect.minY + delta.height, bounds.minY), bounds.maxY - rect.height),
                      width: rect.width, height: rect.height)
    }

    /// The opposite edges stay fixed; dragging through them stops at the minimum size.
    public static func resized(_ rect: CGRect, handle: SelectionHandle, by delta: CGSize, in bounds: CGRect, minimumSize: Double = 3) -> CGRect {
        let rect = rect.intersection(bounds)
        guard !rect.isNull, !rect.isEmpty else { return .zero }
        var left = rect.minX, right = rect.maxX, top = rect.minY, bottom = rect.maxY
        let minimumWidth = min(max(1, minimumSize), rect.width)
        let minimumHeight = min(max(1, minimumSize), rect.height)
        if [.topLeft, .left, .bottomLeft].contains(handle) { left = min(max(left + delta.width, bounds.minX), right - minimumWidth) }
        if [.topRight, .right, .bottomRight].contains(handle) { right = max(min(right + delta.width, bounds.maxX), left + minimumWidth) }
        if [.topLeft, .top, .topRight].contains(handle) { top = min(max(top + delta.height, bounds.minY), bottom - minimumHeight) }
        if [.bottomLeft, .bottom, .bottomRight].contains(handle) { bottom = max(min(bottom + delta.height, bounds.maxY), top + minimumHeight) }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// One uninterrupted press. The logical pointer can differ from the physical
/// pointer after a bounded translation; resuming the drag must not teleport it.
public struct SelectionCreation: Sendable {
    public private(set) var rectangle: CGRect = .zero
    public private(set) var panning = false
    private var anchor: CGPoint
    private var corner: CGPoint
    private var pointer: CGPoint
    private var floating: CGRect = .zero
    private var translated = false

    public init(start: CGPoint) { anchor = start; corner = start; pointer = start }

    public mutating func beginPan() {
        guard !panning, !rectangle.isEmpty else { return }
        panning = true
        floating = rectangle
    }
    public mutating func endPan() {
        guard panning else { return }
        let reverseX = corner.x < anchor.x, reverseY = corner.y < anchor.y
        anchor = CGPoint(x: reverseX ? rectangle.maxX : rectangle.minX, y: reverseY ? rectangle.maxY : rectangle.minY)
        corner = CGPoint(x: reverseX ? rectangle.minX : rectangle.maxX, y: reverseY ? rectangle.minY : rectangle.maxY)
        panning = false
        translated = true
    }

    public mutating func advance(to point: CGPoint, in bounds: CGRect, square: Bool, frame: FrozenFrame?, fixedSize: CapturePixelSize?) {
        let delta = CGSize(width: point.x - pointer.x, height: point.y - pointer.y)
        pointer = point
        if panning {
            // Clamp the accumulator too: the first reverse movement must leave the edge.
            floating = SelectionGeometry.moved(floating, by: delta, in: bounds)
            if let frame {
                let size = SelectionGeometry.pixelSize(for: rectangle, backingScale: frame.scale)
                rectangle = CapturePixelSize(Int(size.width), Int(size.height)).rectangle(at: floating.origin, in: frame) ?? floating
            } else { rectangle = floating }
            return
        }
        if translated && delta == .zero { return }
        corner = translated ? CGPoint(x: corner.x + delta.width, y: corner.y + delta.height) : point
        if !square, let fixedSize, let frame, let fixed = fixedSize.rectangle(at: anchor, in: frame) {
            let origin = CGPoint(x: corner.x < anchor.x ? anchor.x - fixed.width : anchor.x,
                                 y: corner.y < anchor.y ? anchor.y - fixed.height : anchor.y)
            rectangle = fixedSize.rectangle(at: origin, in: frame) ?? fixed
        } else {
            rectangle = SelectionGeometry.rectangle(from: anchor, to: corner, in: bounds, square: square)
        }
    }
}
