import CoreGraphics

/// AppKit desktop coordinates, including screens to the left of the main display.
public enum PinPlacement {
    public static func next(_ requested: CGSize, on screen: CGRect, avoiding panels: [CGRect]) -> CGRect {
        let safe = screen.insetBy(dx: 12, dy: 12)
        let size = CGSize(width: min(safe.width, requested.width), height: min(safe.height, requested.height))
        let occupied = panels.filter { $0.intersects(safe) }
        let right = safe.maxX - size.width, top = safe.maxY - size.height
        var xs = [right, safe.minX], ys = [top, safe.minY]
        for panel in occupied {
            xs += [panel.minX - size.width - 12, panel.maxX + 12, panel.minX - 30, panel.minX + 30]
            ys += [panel.minY - size.height - 12, panel.maxY + 12, panel.minY - 30, panel.minY + 30]
        }
        var best = CGRect(origin: CGPoint(x: right, y: top), size: size)
        var score = CGFloat.infinity
        for y in ys where (safe.minY...top).contains(y) {
            for x in xs where (safe.minX...right).contains(x) {
                let rect = CGRect(origin: CGPoint(x: x, y: y), size: size)
                var cost: CGFloat = 0
                for panel in occupied {
                    let overlap = rect.intersection(panel.insetBy(dx: -10, dy: -10))
                    if !overlap.isNull { cost += overlap.width * overlap.height }
                    // If overlap is inevitable still leave title bars and close buttons reachable.
                    if abs(x - panel.minX) < 24 && abs(rect.maxY - panel.maxY) < 24 { cost += size.width * size.height * 8 }
                }
                if cost == 0 { return rect }
                if cost < score { score = cost; best = rect }
            }
        }
        return best
    }

    public static func zoom(_ frame: CGRect, factor: CGFloat, pivot: CGPoint,
                            chrome: CGFloat, minimum: CGSize, screen: CGRect) -> CGRect {
        let body = frame.height - chrome
        guard factor.isFinite, factor > 0, body > 0, frame.width > 0, screen.height > chrome else { return frame }
        let low = max(minimum.width / frame.width, (minimum.height - chrome) / body)
        let high = min(screen.width / frame.width, (screen.height - chrome) / body)
        let change = min(high, max(low, factor))
        let w = (frame.width * change).rounded(), h = (body * change + chrome).rounded()
        let x = frame.minX - (w - frame.width) * pivot.x / frame.width
        let y = frame.minY - (h - frame.height) * pivot.y / body
        return CGRect(x: max(screen.minX, min(screen.maxX - w, x.rounded())),
                      y: max(screen.minY, min(screen.maxY - h, y.rounded())), width: w, height: h)
    }
}
