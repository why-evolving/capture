import Testing
import CoreGraphics
@testable import CaptureCore

@Test(arguments: [1.0, 2.0])
func fitNeverLeavesTheFrozenSelection(_ scale: Double) throws {
    let page = CGRect(x: 0, y: 0, width: 480, height: 294)
    let c = try #require(CGContext(data: nil, width: Int(page.width * scale), height: Int(page.height * scale),
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    c.translateBy(x: 0, y: page.height * scale)
    c.scaleBy(x: scale, y: -scale)
    c.setFillColor(gray: 0.2, alpha: 1); c.fill(page)
    let box = CGRect(x: 120, y: 63, width: 188, height: 49)
    let neighbor = box.offsetBy(dx: 0, dy: 72)
    let coarse = CGRect(x: 98.25, y: 51.5, width: 227, height: 81)
    c.setFillColor(gray: 0.76, alpha: 1); c.fill(box); c.fill(neighbor)
    let source = try FrozenFrame(image: #require(c.makeImage()), pointSize: page.size)
    let proposal = try #require(try ContentFit.proposal(in: source, selection: coarse))
    #expect(coarse.contains(proposal) && proposal.contains(box))
    #expect(proposal.width <= box.width + 4 && proposal.height <= box.height + 4)
    #expect(!neighbor.intersects(proposal))
    #expect(try ContentFit.proposal(in: source, selection: coarse.union(neighbor.insetBy(dx: -20, dy: -18))) == nil)
    #expect(try ContentFit.proposal(in: source, selection: box.offsetBy(dx: 40, dy: 0)) == nil)
    #expect(try ContentFit.proposal(in: source, selection: page.offsetBy(dx: -4, dy: 1)) == nil)
}
