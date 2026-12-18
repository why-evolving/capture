import CoreGraphics
import Foundation

public enum ScrollSide: Sendable { case above, below }

public enum ScrollPlacement: Equatable, Sendable {
    case covered
    case extend(ScrollSide, rows: Int)
    case uncertain
}

/// The full-resolution document and a 64-column luminance index. One row of
/// the index always represents exactly one row of the original screenshot.
public struct ScrollCanvas: Sendable {
    public let image: CGImage
    public let frameHeight: Int
    fileprivate let index: [UInt8]
    private let lastFrame: [UInt8]
    fileprivate static let heightLimit = 19_500
    public var remainingRows: Int {
        min(Self.heightLimit, StyleCompositor.maximumPixels / image.width) - image.height
    }

    public init(first: CGImage) throws {
        guard first.height <= Self.heightLimit,
              first.width <= StyleCompositor.maximumPixels / first.height else { throw CaptureFailure.imageTooLarge }
        guard let samples = ImageStitcher.grayscale(first) else { throw CaptureFailure.encoding }
        self.init(image: first, frameHeight: first.height, index: samples, lastFrame: samples)
    }

    fileprivate init(image: CGImage, frameHeight: Int, index: [UInt8], lastFrame: [UInt8]) {
        self.image = image
        self.frameHeight = frameHeight
        self.index = index
        self.lastFrame = lastFrame
    }

    public func inspect(_ frame: CGImage) throws -> ScrollJunction {
        guard frame.width == image.width, frame.height == frameHeight else { throw CaptureFailure.invalidImage }
        guard let samples = ImageStitcher.grayscale(frame) else { throw CaptureFailure.encoding }
        let match = ScrollSearch(canvas: index, frame: samples)
        let placement = try samples == lastFrame ? .covered : match.placement()
        let top = placement == .uncertain ? match.manualInset(match.top, fromEnd: false) : match.top
        let bottom = placement == .uncertain ? match.manualInset(match.bottom, fromEnd: true) : match.bottom
        return ScrollJunction(canvas: self, frame: frame, samples: samples,
                              top: top, bottom: bottom, placement: placement)
    }
}

private struct ScrollSearch {
    let canvas: [UInt8]
    let frame: [UInt8]
    let top: Int
    let bottom: Int
    static let columns = 64

    // Ignore the outer edges (selection border, scrollbar) when detecting motion.
    private static func distance(_ a: [UInt8], _ i: Int, _ b: [UInt8], _ j: Int) -> Double {
        var sum = 0
        for x in 2..<(columns - 2) {
            sum += abs(Int(a[i * columns + x]) - Int(b[j * columns + x]))
        }
        return Double(sum) / Double(columns - 4)
    }

    init(canvas: [UInt8], frame: [UInt8]) {
        let height = frame.count / Self.columns
        let length = canvas.count / Self.columns
        func stationary(_ fromEnd: Bool) -> Int {
            var rows = 0
            while rows < height / 3 {
                let f = fromEnd ? height - 1 - rows : rows
                let c = fromEnd ? length - 1 - rows : rows
                if Self.distance(frame, f, canvas, c) > 0.5 { break }
                rows += 1
            }
            return rows
        }
        self.canvas = canvas
        self.frame = frame
        top = stationary(false)
        bottom = stationary(true)
    }

    // When body movement is verified, uniform fixed bars are meaningful.
    // Without a match, shared whitespace alone must not limit manual joins.
    func manualInset(_ rows: Int, fromEnd: Bool) -> Int {
        guard rows > 1 else { return 0 }
        let start = fromEnd ? frame.count / Self.columns - rows : 0
        for i in 1..<rows where Self.distance(frame, start + i, frame, start + i - 1) > 1 {
            return rows
        }
        return 0
    }

    func placement() throws -> ScrollPlacement {
        let h = frame.count / Self.columns
        let length = canvas.count / Self.columns
        guard h >= 120 else { return .uncertain }

        // Prefer ink edges to blank rows. Prefix indices make the texture
        // probes constant-cost for every possible overlap in the document.
        var edges = [Int]()
        var prefix = [0]
        for row in 0..<h {
            if row > 0 && Self.distance(frame, row, frame, row - 1) > 1 { edges.append(row) }
            prefix.append(edges.count)
        }
        let minimum = min(140, max(36, h / 5))
        let span = h - top - bottom - minimum
        guard span >= 1, edges.count >= 4 else { return .uncertain }
        var best = Double.infinity, second = Double.infinity, origin = 0
        for position in -span...(length - h + span) {
            if position.isMultiple(of: 128) { try Task.checkCancellation() }
            let start = max(0, -position) + top
            let end = min(h, length - position) - bottom
            let first = prefix[start + 1], count = prefix[end] - first
            guard count >= 4 else { continue }
            func score(_ probes: Int) -> Double {
                var sum = 0.0
                for i in 0..<probes {
                    let row = edges[first + i * (count - 1) / (probes - 1)]
                    sum += Self.distance(frame, row, canvas, row + position)
                    if sum > Double(probes) * 4 { return .infinity }
                }
                return sum / Double(probes)
            }
            guard score(6) < 4 else { continue }
            let edgeError = score(min(count, 96))
            guard edgeError < 3 else { continue }
            // Verify the whole overlap too: do not match a single repeated
            // heading when the rest of the page differs.
            var sum = 0.0, rows = 0
            for row in stride(from: start, to: end, by: max(1, (end - start) / 192)) {
                sum += Self.distance(frame, row, canvas, row + position)
                rows += 1
            }
            let error = sum / Double(rows)
            guard error < 2 else { continue }
            let value = edgeError + error
            if value < best {
                second = best
                best = value
                origin = position
            } else {
                second = min(second, value)
            }
            if second < 0.35 { return .uncertain }
        }
        guard best.isFinite, second - best >= 0.35 else { return .uncertain }
        if origin < 0 { return .extend(.above, rows: -origin) }
        if origin + h > length { return .extend(.below, rows: origin + h - length) }
        return .covered
    }
}

/// The suggested join and the manual correction both use this frozen pair.
/// Neither path can change the document until a complete new canvas exists.
public struct ScrollJunction: Sendable {
    fileprivate let canvas: ScrollCanvas
    fileprivate let frame: CGImage
    fileprivate let samples: [UInt8]
    fileprivate let top: Int
    fileprivate let bottom: Int
    public let placement: ScrollPlacement

    public var maximumRows: Int {
        min(frame.height - top - bottom, canvas.remainingRows)
    }

    public func join(_ side: ScrollSide, rows: Int) throws -> ScrollCanvas {
        let (image, seam) = try render(side, rows: rows, preview: false)
        // Splice the 64-column index at the same pixel as the full-size image.
        // Avoid rescanning the entire long document on every new frame.
        let upper = side == .above ? samples : canvas.index
        let lower = side == .above ? canvas.index : samples
        let index = upper.prefix(seam * ScrollSearch.columns) + lower.suffix((image.height - seam) * ScrollSearch.columns)
        return ScrollCanvas(image: image, frameHeight: frame.height, index: Array(index), lastFrame: samples)
    }

    public func seamPreview(_ side: ScrollSide, rows: Int) throws -> CGImage {
        try render(side, rows: rows, preview: true).image
    }

    private func render(_ side: ScrollSide, rows: Int, preview: Bool) throws -> (image: CGImage, seam: Int) {
        guard rows > 0, rows <= maximumRows else { throw CaptureFailure.imageTooLarge }
        let upper = side == .above ? frame : canvas.image
        let lower = side == .above ? canvas.image : frame
        let height = canvas.image.height + rows
        let offset = height - lower.height
        // Cut through the middle of the shared *body*, not at the edge of
        // either screenshot. This keeps just one sticky header and footer.
        let seam = (offset + top + upper.height - bottom) / 2
        let radius = min(160, seam, height - seam)
        let from = preview ? seam - radius : 0
        let to = preview ? seam + radius : height
        guard let context = CGContext(data: nil, width: frame.width, height: to - from,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let head = upper.cropping(to: CGRect(x: 0, y: from, width: frame.width, height: seam - from)),
              let tail = lower.cropping(to: CGRect(x: 0, y: seam - offset, width: frame.width, height: to - seam))
        else { throw CaptureFailure.encoding }
        context.interpolationQuality = .none
        context.setBlendMode(.copy)
        context.draw(head, in: CGRect(x: 0, y: tail.height, width: head.width, height: head.height))
        context.draw(tail, in: CGRect(x: 0, y: 0, width: tail.width, height: tail.height))
        guard let result = context.makeImage() else { throw CaptureFailure.encoding }
        return (result, seam)
    }
}
