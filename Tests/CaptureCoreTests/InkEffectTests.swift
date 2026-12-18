import CoreGraphics
import Foundation
import Testing
@testable import CaptureCore

private func fixture(stripes: Bool = false) throws -> CGImage {
    let context = try #require(CGContext(data:nil, width:512, height:256, bitsPerComponent:8, bytesPerRow:0,
                                         space:CGColorSpace(name:CGColorSpace.sRGB)!, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray:1,alpha:1))
    context.fill(CGRect(x:0,y:0,width:512,height:256))
    if stripes {
        context.setFillColor(CGColor(gray:0,alpha:1))
        for x in stride(from:0,to:512,by:16) { context.fill(CGRect(x:x,y:0,width:8,height:256)) }
    }
    return try #require(context.makeImage())
}

private func red(_ image: CGImage, at x: Int, _ y: Int) throws -> Int {
    let sample = try #require(image.cropping(to:CGRect(x:x,y:y,width:1,height:1)))
    let context = try #require(CGContext(data:nil, width:1, height:1, bitsPerComponent:8,bytesPerRow:4,
                                         space:CGColorSpace(name:CGColorSpace.sRGB)!, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(sample,in:CGRect(x:0,y:0,width:1,height:1))
    return Int(try #require(context.data?.load(as:UInt8.self)))
}


@Test func inkBrushFollowsPathAndProtectsRecognition() throws {
    let source = try fixture(stripes:true)
    let frame = try FrozenFrame(image:source, pointSize:CGSize(width:256,height:128))
    let crop = CGRect(x:32,y:16,width:192,height:96)
    let cropped = try frame.cropped(to:crop)
    for kind in [AnnotationKind.redact,.pixelate,.blur] {
        var brush = Annotation(kind:kind,start:UnitPoint(0.0,0.25),end:UnitPoint(0.5,0.75),lineWidth:32)
        brush.points = [brush.start, UnitPoint(0.5,0.25),brush.end]
        if kind == .blur { brush.blurRadius = 24 }
        let edits = frame.edits(for:crop, marks:[brush])
        let path = try #require(edits.annotations.first)
        #expect(path.points!.first!.x < 0)
        #expect(path.handles.isEmpty)
        #expect(path.hits(CGPoint(x:108,y:32),size:CGSize(width:384,height:192),pixelsToPoints:1))
        #expect(!path.hits(CGPoint(x:108,y:100),size:CGSize(width:384,height:192),pixelsToPoints:1))
        let image = try EditedImageRenderer.render(cropped, edits:edits)
        #expect(try red(image, at:108,100) == 255)
        let center = try red(image, at:108,32)
        #expect(center < 244 && center > 0)
        if kind == .blur { #expect(center > 64) }
        let protected = try EditedImageRenderer.render(cropped, edits:edits.recognitionEdits)
        #expect(try red(protected, at:108,32) < 28)
        #expect(try red(protected, at:204,144) < 28)
        #expect(try red(protected, at:108,100) == 255)
        #expect(try red(cropped, at:108,32) == 255)
        var project = CaptureProject(name:"Brush",originalPNG:try StyleCompositor.encode(cropped),style:CaptureStyle(),useStyle:false,edits:edits)
        #expect(project.version == 4)
        #expect(try CaptureProject.decode(project.encoded()).edits == edits)
        project.version = 3
        #expect(!project.isValid)
    }
}

@Test func inkMaskMethodsClipAndKeepEarlierOpaqueProtection() throws {
    let source = try fixture(stripes:true)
    var edits = ImageEdits()
    var solid = Annotation(kind:.redact,start:UnitPoint(0.3,0.25),end:UnitPoint(0.3,0.25),lineWidth:55)
    solid.points = [solid.start]
    var blur = Annotation(kind:.blur,start:UnitPoint(0.2,0.2),end:UnitPoint(0.8,0.8))
    blur.blurRadius = 6
    edits.annotations = [solid,blur]
    let image = try EditedImageRenderer.render(source, edits:edits)
    #expect(try red(image, at:156,64) < 28)
    #expect(try red(image, at:316,96) < 242)
    #expect(try red(image, at:12,64) == 255)
    #expect(try red(EditedImageRenderer.render(source, edits:edits.recognitionEdits), at:316,96) < 28)
    edits.annotations[1].blurRadius = 500
    #expect(!edits.isValid)
    edits.annotations = [solid]
    edits.annotations[0].points = []
    #expect(!edits.isValid)
}

@Test func inkCalloutAndWatermarkSurviveFlipRebaseAndReopen() throws {
    let source = try fixture()
    let frame = try FrozenFrame(image:source, pointSize:CGSize(width:256,height:128))
    var label = Annotation(kind:.callout,start:UnitPoint(0.5,0.25),end:UnitPoint(0.75,0.5),
                           color:RGBColor(hex:"003377"),lineWidth:4,text:"这里")
    let pin = label.start.x
    let flipped = label.flipCallout(in:UnitRect())
    #expect(flipped)
    #expect(label.end.x == pin && label.labelOnLeft == true)
    let clipped = label.flipCallout(in:UnitRect(x:0,y:0,width:0.6,height:1))
    #expect(!clipped)
    var watermark = Annotation(kind:.watermark,start:UnitPoint(0.2,0.6),end:UnitPoint(0.8,0.84),
                               color:RGBColor(hex:"000000"),lineWidth:6,text:"SAMPLE")
    watermark.opacity = 0.25
    let crop = CGRect(x:32,y:16,width:192,height:96)
    let edits = frame.edits(for:crop,marks:[watermark,label])
    #expect(edits.isValid && edits.annotations.map(\.kind) == [.callout,.watermark])
    let original = try frame.cropped(to:crop)
    let project = CaptureProject(name:"Labels",originalPNG:try StyleCompositor.encode(original),style:CaptureStyle(),useStyle:false,edits:edits)
    let reopened = try CaptureProject.decode(project.encoded())
    #expect(reopened.version == 4 && reopened.edits == edits)
    let image = try EditedImageRenderer.render(reopened.image(),edits:reopened.edits)
    #expect(try red(image, at:192,64) < 40)
    #expect(try red(image, at:220,64) == 255)
    let text = try stride(from:48,to:188,by:2).map { try red(image,at:$0,138) }
    #expect(text.contains { $0 < 240 } && (text.min() ?? 0) > 170)
    watermark.opacity = -1
    #expect(!frame.edits(for:crop,marks:[watermark]).isValid)
    let plain = CaptureProject(name:"Plain",originalPNG:project.originalPNG,style:CaptureStyle(),useStyle:false)
    #expect(try CaptureProject.decode(plain.encoded()).edits.isEmpty && plain.version == 1)
}

@Test func inkSpotlightDimsOutsideTheSelectedCropOnly() throws {
    let frame = try FrozenFrame(image:fixture(), pointSize:CGSize(width:256,height:128))
    let crop = CGRect(x:32,y:16,width:192,height:96)
    let mark = Annotation(kind:.spotlight,start:UnitPoint(0.25,0.25),end:UnitPoint(0.75,0.75))
    let edits = frame.edits(for:crop,marks:[mark])
    let image = try EditedImageRenderer.render(frame.cropped(to:crop), edits:edits)
    #expect(try red(image,at:32,20) < 160)
    #expect(try red(image,at:192,96) == 255)
    #expect(try red(frame.image,at:96,52) == 255)
}

@Test func backtrackingOnARedactionNeverLetsLaterEffectsExposePixels() throws {
    let image = try fixture()
    let a = UnitPoint(0.2,0.5), b = UnitPoint(0.8,0.5)
    var mask = Annotation(kind:.redact,start:a,end:a,lineWidth:34)
    mask.points = [a,b,a]
    for kind in [AnnotationKind.blur, .pixelate] {
        let visual = Annotation(kind:kind,start:UnitPoint(0.1,0.1),end:UnitPoint(0.9,0.9))
        var edits = ImageEdits()
        edits.annotations = [mask,visual]
        let result = try EditedImageRenderer.render(image, edits:edits)
        #expect(try red(result,at:250,128) < 28)
    }
}

@Test func inkCalloutCentersActualChineseGlyphsWithinBadge() throws {
    let source = try fixture()
    var edits = ImageEdits()
    let label = Annotation(kind:.callout, start:UnitPoint(0.25,0.25), end:UnitPoint(0.75,0.75),
                           color:RGBColor(hex:"002244"), lineWidth:4, text:"检查这里")
    edits.annotations = [label]
    let output = try EditedImageRenderer.render(source, edits:edits)
    // The 256 x 128 source-pixel label has a 33 px leader on its left.
    let badge = CGRect(x:161, y:64, width:223, height:128)
    let context = try #require(CGContext(data:nil,width:512,height:256,bitsPerComponent:8,bytesPerRow:2048,
                                         space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(output,in:CGRect(x:0,y:0,width:512,height:256))
    let rgba = try #require(context.data?.assumingMemoryBound(to:UInt8.self))
    var ink = CGRect.null
    for y in 73..<183 {
        for x in 170..<375 where rgba[(y*512+x)*4] > 165 {
            ink = ink.union(CGRect(x:x,y:y,width:1,height:1))
        }
    }
    #expect(ink.width > 40)
    #expect(abs(ink.midX-badge.midX) <= 1.5)
    #expect(abs(ink.midY-badge.midY) <= 1.5)
}
