import Testing
import Foundation
import CoreGraphics
@testable import CaptureCore

@Test(arguments: [1.0, 2.0])
func exactPixelSelections(_ scale: Double) throws {
    let context = try #require(CGContext(data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 6400,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let frame = try FrozenFrame(image: #require(context.makeImage()), pointSize: CGSize(width: 1600/scale, height: 900/scale))
    for point in [CGPoint(x: 0.3, y: 13.1), CGPoint(x: 1570, y: 890), CGPoint(x: -250, y: -65)] {
        let rect = try #require(CapturePixelSize(1201, 601).rectangle(at: point, in: frame))
        let crop = try frame.cropped(to: rect)
        #expect(crop.width == 1201 && crop.height == 601)
    }
    #expect(CapturePixelSize(1601, 900).rectangle(at: .zero, in: frame) == nil)
    #expect(!CapturePixelSize(Int.max, Int.max).isValid)
}

@Test func lensAvoidsCursorEdgeAndControls() throws {
    let area = CGRect(x: 0, y: 0, width: 560, height: 420)
    let button = CGRect(x: 210, y: 212, width: 240, height: 32)
    for p in [CGPoint(x: 11, y: 408), CGPoint(x: 549, y: 10), CGPoint(x: 230, y: 170)] {
        let lens = try #require(SelectionGeometry.loupe(at: p, in: area, avoiding: [button]))
        #expect(area.contains(lens) && !lens.contains(p) && !lens.intersects(button))
    }
    let legacy = try JSONDecoder().decode(CaptureOptions.self, from: Data(#"{"delay":3,"includeCursor":true}"#.utf8))
    #expect(legacy.fixedSize == nil && legacy.reviewPrivacy == nil && legacy.isValid)
}

@Test(arguments: [1.0, 2.0])
func translateThenResumeInAllDirections(_ scale: Double) throws {
    let bounds = CGRect(x:0,y:0,width:640,height:440)
    let c = try #require(CGContext(data:nil,width:Int(bounds.width*scale),height:Int(bounds.height*scale),
        bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    let frame = try FrozenFrame(image:#require(c.makeImage()),pointSize:bounds.size)
    for dx: CGFloat in [-1,1] {
        for dy: CGFloat in [-1,1] {
            let start = CGPoint(x:310,y:208)
            let end = CGPoint(x:start.x+dx*151/scale,y:start.y+dy*109/scale)
            var d = SelectionCreation(start:start)
            d.advance(to:end,in:bounds,square:false,frame:frame,fixedSize:nil)
            d.beginPan()
            let moved = CGPoint(x:end.x+20,y:end.y+10)
            d.advance(to:moved,in:bounds,square:false,frame:frame,fixedSize:nil)
            let locked = SelectionGeometry.pixelRectangle(for:d.rectangle,backingScale:scale)
            #expect(locked.size == CGSize(width:151,height:109))
            d.endPan()
            let continued = CGPoint(x:moved.x+dx*17,y:moved.y+dy*15)
            d.advance(to:continued,in:bounds,square:false,frame:frame,fixedSize:nil)
            #expect(d.rectangle == SelectionGeometry.rectangle(from:CGPoint(x:330,y:218),to:continued,in:bounds))
            d.beginPan()
            d.advance(to:CGPoint(x:1500,y:1260),in:bounds,square:false,frame:frame,fixedSize:nil)
            #expect(d.rectangle.maxX == 640 && d.rectangle.maxY == 440)
            d.advance(to:CGPoint(x:1499,y:1259),in:bounds,square:false,frame:frame,fixedSize:nil)
            #expect(d.rectangle.maxX == 639 && d.rectangle.maxY == 439)
            d.endPan()
            d.advance(to:CGPoint(x:1498,y:1258),in:bounds,square:false,frame:frame,fixedSize:nil)
            #expect(bounds.contains(d.rectangle))
            let expected = CGSize(width: 151/scale + 17 - dx, height: 109/scale + 15 - dy)
            #expect(d.rectangle.size == expected)
        }
    }
    let fixed = CapturePixelSize(211,141)
    var d = SelectionCreation(start:CGPoint(x:28,y:42))
    d.advance(to:CGPoint(x:45,y:50),in:bounds,square:false,frame:frame,fixedSize:fixed)
    d.beginPan()
    d.advance(to:CGPoint(x:64,y:75),in:bounds,square:false,frame:frame,fixedSize:fixed)
    d.endPan()
    d.advance(to:CGPoint(x:68,y:78),in:bounds,square:false,frame:frame,fixedSize:fixed)
    #expect(d.rectangle == fixed.rectangle(at:CGPoint(x:47,y:67),in:frame))
}
