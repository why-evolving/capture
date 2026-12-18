import Testing
import Foundation
import CoreGraphics
@testable import CaptureCore

// Consecutive views of one page, with optional stationary bars drawn at both
// ends. Check every pixel (including bars), not just the output dimensions.
private func page(_ start: Int, height: Int = 320, header: Int = 0, footer: Int = 0,
                  period: Int = 1_000_000, width: Int = 96) throws -> CGImage {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let bytes = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
    for y in 0..<height {
        let id = y < header ? y + 30_000 : y >= height - footer ? 40_000 + height - y : (y + start) % period
        var seed = UInt32(id) &* 2_654_435_761
        for x in 0..<width {
            let p = (y * width + x) * 4
            seed = 1_664_525 &* seed &+ 1_013_904_223
            bytes[p] = UInt8(truncatingIfNeeded: seed >> 24)
            bytes[p + 1] = UInt8(truncatingIfNeeded: seed >> 16)
            bytes[p + 2] = UInt8(truncatingIfNeeded: seed >> 8)
            bytes[p + 3] = 255
        }
    }
    return try #require(context.makeImage())
}

private func samePixels(_ image: CGImage, _ expected: CGImage) throws -> Bool {
    guard image.width == expected.width && image.height == expected.height else { return false }
    func pixels(_ source: CGImage) throws -> Data {
        let context = try #require(CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
            bytesPerRow: source.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
        return Data(bytes: try #require(context.data), count: source.width * 4 * source.height)
    }
    return try pixels(image) == pixels(expected)
}

@Test(arguments: [(0, 0), (50, 25), (0, 68), (74, 0)])
func scrollCanvasExtendsBothEndsAfterRevisitingInterior(header: Int, footer: Int) throws {
    func view(_ start: Int, _ height: Int = 320) throws -> CGImage {
        try page(start, height: height, header: header, footer: footer)
    }
    var canvas = try ScrollCanvas(first: view(120))
    var low = 120, high = 120
    for y in [120, 240, 227, 119, 0, 80, 210, 240, 360, 362, 221, 14, 0] {
        let pair = try canvas.inspect(view(y))
        let expected: ScrollPlacement = y < low ? .extend(.above, rows: low - y)
            : y > high ? .extend(.below, rows: y - high) : .covered
        try #require(pair.placement == expected)
        if case .extend(let side, let rows) = pair.placement {
            canvas = try pair.join(side, rows: rows)
            low = min(low, y)
            high = max(high, y)
        }
        #expect(try samePixels(canvas.image, view(low, 320 + high - low)))
    }
}

@Test func scrollCanvasRejectsAmbiguousAndUnrelatedPagesWithoutDiscardingSource() throws {
    let repeated = try ScrollCanvas(first: page(0, period: 20))
    #expect(try repeated.inspect(page(5, period: 20)).placement == .uncertain)
    let blank = try ScrollCanvas(first: page(0, period: 1))
    #expect(try blank.inspect(page(55, period: 1)).placement == .covered)
    let canvas = try ScrollCanvas(first: page(100))
    #expect(try canvas.inspect(page(650)).placement == .uncertain)
    #expect(try canvas.inspect(page(185)).placement == .extend(.below, rows: 85))
    #expect(throws: CaptureFailure.self) { try canvas.inspect(page(1, width: 64)) }
    #expect(throws: CaptureFailure.self) { try canvas.inspect(page(1, height: 319)) }
    #expect(try samePixels(canvas.image, page(100)))
}

@Test func scrollCanvasManualCorrectionComposesTheSamePixelsAsItsPreview() throws {
    let canvas = try ScrollCanvas(first: page(300))
    for direction in [ScrollSide.above, .below] {
        let start = direction == .above ? 0 : 600
        let pair = try canvas.inspect(page(start))
        try #require(pair.placement == .uncertain)
        let preview = try pair.seamPreview(direction, rows: 300)
        let result = try pair.join(direction, rows: 300)
        let expected = try page(min(start, 300), height: 620)
        #expect(try samePixels(result.image, expected))
        let crop = try #require(expected.cropping(to: CGRect(x: 0, y: 150, width: 96, height: 320)))
        #expect(try samePixels(preview, crop))
        #expect(throws: CaptureFailure.self) { try pair.join(direction, rows: 0) }
        #expect(throws: CaptureFailure.self) { try pair.seamPreview(direction, rows: Int.max) }
    }
}

@Test func scrollCanvasManualCorrectionKeepsWhitespaceBetweenSparseCards() throws {
    // A 180 px scroll shares only blank space. The unequal cards are in the
    // first and last 180 px of the source; neither is a fixed header/footer.
    let context = try #require(CGContext(data: nil, width: 96, height: 540, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 96, height: 540))
    context.setFillColor(CGColor(gray: 0.1, alpha: 1))
    context.fill(CGRect(x: 10, y: 130, width: 62, height: 20))
    context.fill(CGRect(x: 18, y: 390, width: 53, height: 20))
    let source = try #require(context.makeImage())
    let top = try #require(source.cropping(to: CGRect(x: 0, y: 0, width: 96, height: 360)))
    let bottom = try #require(source.cropping(to: CGRect(x: 0, y: 180, width: 96, height: 360)))
    for side in [ScrollSide.below, .above] {
        let canvas = try ScrollCanvas(first: side == .below ? top : bottom)
        let pair = try canvas.inspect(side == .below ? bottom : top)
        #expect(pair.placement == .uncertain)
        try #require(pair.maximumRows >= 180)
        let corrected = try pair.join(side, rows: 180)
        #expect(try samePixels(corrected.image, source))
    }
}

@Test func scrollCanvasKeepsUniformFixedBarsWhenMovementIsConfirmed() throws {
    func view(_ start: Int, height: Int = 320) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 96, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(try page(start, height: height), in: CGRect(x: 0, y: 0, width: 96, height: height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 96, height: 24))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: height - 50, width: 96, height: 50))
        return try #require(context.makeImage())
    }
    let canvas = try ScrollCanvas(first: view(0))
    let pair = try canvas.inspect(view(110))
    try #require(pair.placement == .extend(.below, rows: 110))
    let result = try pair.join(.below, rows: 110)
    #expect(try samePixels(result.image, view(0, height: 430)))
}

@Test func scrollCanvasCapsLengthBeforeAllocatingOutput() throws {
    #expect(throws: CaptureFailure.self) { try ScrollCanvas(first: page(0, height: 19_501, width: 4)) }
    let canvas = try ScrollCanvas(first: page(0, height: 19_500, width: 4))
    let pair = try canvas.inspect(page(0, height: 19_500, width: 4))
    #expect(pair.maximumRows == 0)
    #expect(throws: CaptureFailure.self) { try pair.join(.above, rows: 1) }
}

@Test func scrollCanvasUsesTextEdgesInsteadOfRepeatingWhiteMargins() throws {
    let context = try #require(CGContext(data: nil, width: 1440, height: 900, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 1440, height: 900))
    context.setFillColor(CGColor(gray: 0.12, alpha: 1))
    for y in [145, 243, 256, 359, 383, 409, 550, 692, 730] {
        for x in stride(from: 130, to: 350 + y % 180, by: 15) {
            context.fill(CGRect(x: x, y: y, width: 7, height: 6 + x % 7))
        }
    }
    let source = try #require(context.makeImage())
    func crop(_ y: Int, _ height: Int = 600) throws -> CGImage {
        try #require(source.cropping(to: CGRect(x: 0, y: y, width: 1440, height: height)))
    }
    let canvas = try ScrollCanvas(first: crop(0))
    let pair = try canvas.inspect(crop(145))
    try #require(pair.placement == .extend(.below, rows: 145))
    let joined = try pair.join(.below, rows: 145)
    #expect(try samePixels(joined.image, crop(0, 745)))
    #expect(try joined.inspect(crop(145)).placement == .covered)
}

@Test func scrollTrimMatchesVisibleEdgesAndPreservesEveryInteriorPixel() throws {
    let image = try page(17, height: 631, width: 183)
    var trim = ScrollTrim(height: image.height)
    #expect(try trim.image(image) === image)
    trim.set(.top, rows: 57); trim.set(.bottom, rows: 33)
    #expect(trim.changed && trim.remaining == 541)
    #expect(try samePixels(trim.image(image), page(74, height: 541, width: 183)))
    #expect(try samePixels(trim.image(image, edge: .top, rows: 123), page(74, height: 123, width: 183)))
    #expect(try samePixels(trim.image(image, edge: .bottom, rows: 121), page(494, height: 121, width: 183)))
    trim.set(.bottom, rows: Int.max); trim.set(.top, rows: Int.min)
    #expect(trim.top == 57 && trim.bottom == 33)
    trim.set(.bottom, rows: trim.maximum(.bottom))
    #expect(trim.remaining == 16 && trim.maximum(.top) == 57)
    #expect(try samePixels(trim.image(image, edge: .bottom, rows: 280), page(74, height: 16, width: 183)))
    #expect(throws: CaptureFailure.self) { try trim.image(page(17)) }
    #expect(throws: CaptureFailure.self) { try trim.image(image, edge: .top, rows: 0) }
}
