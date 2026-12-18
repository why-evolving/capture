import AppKit
import CaptureCore

extension SelectionView {
    /// A preview has corner strokes instead of handles. The label belongs to
    /// the overlay drawing, never a subview that could intercept a mouse press.
    func drawWindowPreview(_ rect: CGRect, pointer: CGPoint) {
        let blue = CaptureTheme.accentNS
        let edge = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        edge.lineWidth = 2
        NSColor.white.withAlphaComponent(0.95).setStroke()
        edge.stroke()
        blue.setStroke()
        edge.lineWidth = 1.5
        edge.setLineDash([6, 3], count: 2, phase: 0)
        edge.stroke()

        let corners = NSBezierPath()
        let length = min(13, min(rect.width, rect.height) / 3)
        for x in [rect.minX + 1.5, rect.maxX - 1.5] {
            for y in [rect.minY + 1.5, rect.maxY - 1.5] {
                corners.move(to: CGPoint(x: x, y: y + (y < rect.midY ? length : -length)))
                corners.line(to: CGPoint(x: x, y: y))
                corners.line(to: CGPoint(x: x + (x < rect.midX ? length : -length), y: y))
            }
        }
        corners.lineWidth = 3
        corners.stroke()

        let size = SelectionGeometry.pixelSize(for: rect, backingScale: frozenFrame?.scale ?? scale)
        let pixels = "\(Int(size.width)) × \(Int(size.height)) px"
        let label = NSMutableAttributedString()
        func append(_ value: String, _ font: NSFont, _ color: NSColor) {
            label.append(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color]))
        }
        append(task == .text ? "单击提取文字" : (task == .scroll ? "单击选范围" : "单击选中"), .systemFont(ofSize: 12, weight: .semibold), blue)
        append("   " + pixels, .monospacedDigitSystemFont(ofSize: 12, weight: .medium), .labelColor)
        if bounds.width >= 330 {
            append("   ·   拖动自由框选", .systemFont(ofSize: 12, weight: .regular), .secondaryLabelColor)
        }
        let width = ceil(label.size().width) + 28
        let x = max(8, min(rect.midX - width / 2, bounds.maxX - width - 8)).rounded()
        let y: CGFloat
        let top: CGFloat = taskBar.isHidden ? 20 : taskBar.frame.maxY + 10
        if rect.minY >= top + 42 { y = rect.minY - 42 }
        else if rect.maxY <= bounds.maxY - 50 { y = max(top, rect.maxY + 10) }
        else { y = pointer.y < bounds.midY ? bounds.maxY - 52 : top }
        let badge = CGRect(x: x, y: y.rounded(), width: width, height: 32)
        let shape = NSBezierPath(roundedRect: badge, xRadius: 12, yRadius: 12)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowBlurRadius = 9
        shadow.shadowOffset = CGSize(width: 0, height: -2)
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.16)
        shadow.set()
        CaptureTheme.chromeNS.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.separatorColor.setStroke()
        shape.lineWidth = 0.6
        shape.stroke()
        label.draw(at: CGPoint(x: badge.minX + 14, y: (badge.midY - label.size().height / 2).rounded()))
    }
}
