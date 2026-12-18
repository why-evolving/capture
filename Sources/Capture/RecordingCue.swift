import AVFoundation
import CoreText

/// Only a fixed vocabulary can reach the renderer. There is no character or event payload.
enum RecordingChord: String, CaseIterable, Sendable {
  case copy = "⌘C"
  case paste = "⌘V"
  case undo = "⌘Z"
  case redo = "⇧⌘Z"
  case save = "⌘S"
}

struct RecordingCue: Sendable, Equatable {
  enum Mark: Sendable { case arrow, box }
  enum Shape: Sendable, Equatable {
    case click(CGPoint, reduced: Bool)
    case chord(RecordingChord)
    case line(Mark, CGPoint, CGPoint)
  }
  let shape: Shape
  let born: Double
  var end: Double {
    switch shape {
    case .click: born + 0.45
    case .chord: born + 1
    case .line: born + 3
    }
  }

  /// The graphics context, like normalized selection geometry, is top-left based.
  func draw(in ctx: CGContext, size: CGSize, now: Double) {
    guard now >= born, now < end else { return }
    let w = size.width
    let h = size.height
    let unit = min(2.5, max(0.45, min(w, h) / 420))
    func point(_ p: CGPoint) -> CGPoint { CGPoint(x: w * p.x, y: h * p.y) }
    let ink = CGColor(srgbRed: 0.04, green: 0.35, blue: 0.96, alpha: 1)
    let white = CGColor(gray: 1, alpha: 1)
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    switch shape {
    case .click(let position, let reduced):
      let p = point(position)
      let progress = reduced ? 0.5 : (now - born) / 0.45
      let r = (10 + 17 * progress) * unit
      let rect = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
      if !reduced { ctx.setAlpha(min(1, (1 - progress) * 2)) }
      ctx.setFillColor(ink.copy(alpha: 0.18)!)
      ctx.fillEllipse(in: rect)
      ctx.setStrokeColor(white)
      ctx.setLineWidth(5 * unit)
      ctx.strokeEllipse(in: rect)
      ctx.setStrokeColor(ink)
      ctx.setLineWidth(3 * unit)
      ctx.strokeEllipse(in: rect)
    case .line(let mark, let start, let end):
      let a = point(start)
      let b = point(end)
      let path = CGMutablePath()
      if mark == .box {
        path.addRect(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y).standardized)
      } else {
        let angle = atan2(b.y - a.y, b.x - a.x)
        let length = min(14 * unit, hypot(b.x - a.x, b.y - a.y) * 0.45)
        path.move(to: a)
        path.addLine(to: b)
        for direction in [angle - 0.54, angle + 0.54] {
          path.move(to: b)
          path.addLine(
            to: CGPoint(x: b.x - length * cos(direction), y: b.y - length * sin(direction)))
        }
      }
      for (color, width) in [(white, 6.0), (ink, 3.5)] {
        ctx.addPath(path)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width * unit)
        ctx.strokePath()
      }
    case .chord(let label):
      let scale = min(unit, w / 86, h / 45)
      ctx.translateBy(x: w / 2, y: h - 24 * scale)
      ctx.scaleBy(x: scale, y: -scale)
      let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 16, nil)!
      let line = CTLineCreateWithAttributedString(
        NSAttributedString(
          string: label.rawValue,
          attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
          ]))
      let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
      let box = CGRect(x: -bounds.width / 2 - 12, y: -14, width: bounds.width + 24, height: 28)
      ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.09, blue: 0.19, alpha: 0.92))
      ctx.setStrokeColor(white)
      ctx.setLineWidth(1)
      ctx.addPath(CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil))
      ctx.drawPath(using: .fillStroke)
      ctx.textMatrix = .identity
      ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
      CTLineDraw(line, ctx)
    }
  }
}

/// A writer-local scratch pool. The ScreenCaptureKit buffer is never mutated or recycled as a marked frame.
final class RecordingCueCompositor {
  private var pool: CVPixelBufferPool?
  func composite(_ source: CMSampleBuffer, cues: [RecordingCue], now: Double) throws
    -> CMSampleBuffer
  {
    guard cues.contains(where: { $0.born <= now && now < $0.end }) else { return source }
    let failure = RecordingError.message("演示标记无法合成，已停止录屏。")
    guard let input = source.imageBuffer,
      CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA
    else { throw failure }
    let w = CVPixelBufferGetWidth(input)
    let h = CVPixelBufferGetHeight(input)
    if pool == nil {
      let properties: [CFString: Any] = [
        kCVPixelBufferWidthKey: w, kCVPixelBufferHeightKey: h,
        kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
      ]
      guard CVPixelBufferPoolCreate(nil, nil, properties as CFDictionary, &pool) == kCVReturnSuccess
      else { throw failure }
    }
    var output: CVPixelBuffer?
    guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
      let output, CVPixelBufferGetWidth(output) == w, CVPixelBufferGetHeight(output) == h,
      CVPixelBufferLockBaseAddress(input, .readOnly) == kCVReturnSuccess
    else { throw failure }
    defer { CVPixelBufferUnlockBaseAddress(input, .readOnly) }
    guard CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { throw failure }
    defer { CVPixelBufferUnlockBaseAddress(output, []) }
    let inStride = CVPixelBufferGetBytesPerRow(input)
    let outStride = CVPixelBufferGetBytesPerRow(output)
    guard let src = CVPixelBufferGetBaseAddress(input),
      let dest = CVPixelBufferGetBaseAddress(output),
      let context = CGContext(
        data: dest, width: w, height: h, bitsPerComponent: 8, bytesPerRow: outStride,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
          | CGImageAlphaInfo.noneSkipFirst.rawValue)
    else { throw failure }
    for row in 0..<h {
      dest.advanced(by: outStride * row).copyMemory(
        from: src.advanced(by: inStride * row), byteCount: w * 4)
    }
    context.translateBy(x: 0, y: CGFloat(h))
    context.scaleBy(x: 1, y: -1)
    for cue in cues { cue.draw(in: context, size: CGSize(width: w, height: h), now: now) }
    context.flush()
    var format: CMVideoFormatDescription?
    var result: CMSampleBuffer?
    var timing = CMSampleTimingInfo(
      duration: source.duration, presentationTimeStamp: source.presentationTimeStamp,
      decodeTimeStamp: .invalid)
    CVBufferPropagateAttachments(input, output)
    guard
      CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: output,
        formatDescriptionOut: &format) == noErr, let format,
      CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: output, formatDescription: format,
        sampleTiming: &timing, sampleBufferOut: &result) == noErr, let result
    else { throw failure }
    return result
  }
}
