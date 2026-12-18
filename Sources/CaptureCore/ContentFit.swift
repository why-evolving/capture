import CoreGraphics

/// Deliberately conservative: fit one filled rectangle on a calm background. The caller
/// must still preview and accept the proposal; no hit testing outside the selected pixels.
public enum ContentFit {
    public static func proposal(in frame: FrozenFrame, selection: CGRect) throws -> CGRect? {
        guard !selection.isEmpty, selection.width >= 28, selection.height >= 22,
              selection.width * selection.height <= 2_400_000,
              CGRect(origin: .zero, size: frame.pointSize).contains(selection) else { return nil }
        try Task.checkCancellation()
        let region = SelectionGeometry.pixelRectangle(for: selection, backingScale: frame.scale)
        let w = Int(min(region.width, selection.width.rounded(.up)))
        let h = Int(min(region.height, selection.height.rounded(.up)))
        guard w >= 28, h >= 22, let crop = frame.image.cropping(to: region),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let box = try estimate(bytes, width: w, height: h) else { return nil }
        let rect = box.applying(CGAffineTransform(scaleX: region.width / CGFloat(w), y: region.height / CGFloat(h)))
            .offsetBy(dx: region.minX, dy: region.minY).integral
            .applying(CGAffineTransform(scaleX: 1 / frame.scale, y: 1 / frame.scale))
        return selection.contains(rect) ? rect : nil
    }

    /// Compare pixels with the bilinear background implied by the four corners. Require
    /// an uninterrupted margin, dense interior and four long straight edges. Do not rank
    /// competing components: even a small neighbour in the margin vetoes the proposal.
    private static func estimate(_ data: UnsafePointer<UInt8>, width w: Int, height h: Int) throws -> CGRect? {
        func color(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let p = data + ((y * w + x) * 4)
            return SIMD3(Float(p[0]), Float(p[1]), Float(p[2]))
        }
        let tl = color(0, 0), tr = color(w - 1, 0), bl = color(0, h - 1), br = color(w - 1, h - 1)
        let leftStep = (bl - tl) / Float(h - 1), rightStep = (br - tr) / Float(h - 1)
        var rows = [Int](repeating: 0, count: h), cols = [Int](repeating: 0, count: w)
        var firstX = [Int](repeating: w, count: h), lastX = [Int](repeating: -1, count: h)
        var firstY = [Int](repeating: h, count: w), lastY = [Int](repeating: -1, count: w)
        var filled = 0
        for y in 0..<h {
            if y % 16 == 0 { try Task.checkCancellation() }
            let left = tl + Float(y) * leftStep
            let step = (tr + Float(y) * rightStep - left) / Float(w - 1)
            for x in 0..<w {
                let d = color(x, y) - left - Float(x) * step
                guard max(abs(d.x), abs(d.y), abs(d.z)) >= 12 else { continue }
                if x < 3 || x >= w - 3 || y < 3 || y >= h - 3 { return nil }
                rows[y] += 1; cols[x] += 1
                firstX[y] = min(firstX[y], x); lastX[y] = x
                firstY[x] = min(firstY[x], y); lastY[x] = y
                filled += 1
            }
        }
        guard let x0 = cols.firstIndex(where: { $0 > 0 }), let x1 = cols.lastIndex(where: { $0 > 0 }),
              let y0 = rows.firstIndex(where: { $0 > 0 }), let y1 = rows.lastIndex(where: { $0 > 0 }) else { return nil }
        let width = x1 - x0 + 1, height = y1 - y0 + 1
        guard width >= max(20, w / 4), height >= max(15, h / 5),
              filled * 100 >= width * height * 72 else { return nil }

        func continuous(from lo: Int, through hi: Int, counts: [Int], first: [Int], last: [Int],
                        start: Int, end: Int) -> Bool {
            // A capsule's short end is curved, while the long sides must remain straight.
            // Only relax the middle span on the short axis of a clearly elongated shape.
            let span = hi - lo + 1
            let margin = (end - start + 1) > span * 2 ? (span * 3) / 8 : span / 4
            let middle = (lo + margin)...(hi - margin)
            var straight = 0
            for i in lo...hi {
                guard counts[i] > 0 else { return false }
                if middle.contains(i) {
                    guard counts[i] * 2 >= end - start else { return false }
                    if first[i] <= start + 1 && last[i] >= end - 1 { straight += 1 }
                }
            }
            return straight * 10 >= middle.count * 9
        }
        guard continuous(from: y0, through: y1, counts: rows, first: firstX, last: lastX, start: x0, end: x1),
              continuous(from: x0, through: x1, counts: cols, first: firstY, last: lastY, start: y0, end: y1) else { return nil }
        // Keep the antialiased fringe, rather than shaving the first/last row of the target.
        return CGRect(x: x0 - 1, y: y0 - 1, width: width + 2, height: height + 2)
    }
}
