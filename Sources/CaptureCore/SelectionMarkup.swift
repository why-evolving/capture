import CoreGraphics

/// Only a grid phase is retained. No desktop pixels or global screen position enter the project.
public struct SelectionGrid: Codable, Equatable, Sendable {
  public let x: Int, y: Int
  public static let step = 18
  public init(x: Int = 0, y: Int = 0) {
    self.x = x
    self.y = y
  }
  var valid: Bool { (0..<Self.step).contains(x) && (0..<Self.step).contains(y) }

  public func miniature(_ source: CGImage) throws -> CGImage {
    let step = Self.step
    let w = (source.width + x + step - 1) / step
    let h = (source.height + y + step - 1) / step
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard
      let bitmap = CGContext(
        data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
        bytesPerRow: source.width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
      let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self),
      let output = ctx.data?.assumingMemoryBound(to: UInt8.self)
    else { throw CaptureFailure.imageTooLarge }
    bitmap.setBlendMode(.copy)
    bitmap.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
    // Fixed sampling locations: resizing cannot change a complete cell's color.
    // Boundary cells never sample private pixels outside the saved crop.
    for j in 0..<h {
      try Task.checkCancellation()
      for i in 0..<w {
        let l = i * step - x
        let t = j * step - y
        let dest = (j * w + i) * 4
        var red = 0
        var green = 0
        var blue = 0
        if l >= 0 && t >= 0 && l + step <= source.width && t + step <= source.height {
          for cy in [3, 9, 15] {
            for cx in [3, 9, 15] {
              let k = ((t + cy) * source.width + l + cx) * 4
              red += Int(pixels[k])
              green += Int(pixels[k + 1])
              blue += Int(pixels[k + 2])
            }
          }
          red /= 9
          green /= 9
          blue /= 9
        } else {
          red = 15
          green = 15
          blue = 15
        }
        output[dest] = UInt8(red)
        output[dest + 1] = UInt8(green)
        output[dest + 2] = UInt8(blue)
        output[dest + 3] = 255
      }
    }
    guard let image = ctx.makeImage() else { throw CaptureFailure.encoding }
    return image
  }
}

extension Annotation {
  public static let selectionOrder:[AnnotationKind]=[.spotlight,.highlight,.blur,.pixelate,.redact,.arrow,.line,.rectangle,.ellipse,.pen,.counter,.text,.callout,.watermark]
}
extension FrozenFrame {
  public func partialText(in selection:CGRect,marks:[Annotation])->Bool {
    marks.contains { m in
      guard m.kind.isText else {return false}
      let box=m.bounds.pixels(in:pointSize)
      return box.intersects(selection) && !selection.insetBy(dx:-0.001,dy:-0.001).contains(box)
    }
  }
  /// Rebase shapes, not their endpoints, onto the actual integer-pixel crop.
  public func edits(for selection: CGRect, marks: [Annotation]) -> ImageEdits {
    var result = ImageEdits()
    let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    let r = SelectionGeometry.pixelRectangle(for: selection, backingScale: scale).intersection(full)
    guard !r.isNull, !r.isEmpty else { return result }
    let grid = SelectionGrid(
      x: Int(r.minX) % SelectionGrid.step, y: Int(r.minY) % SelectionGrid.step)
    func local(_ p: UnitPoint) -> UnitPoint {
      UnitPoint((p.x * full.width - r.minX) / r.width, (p.y * full.height - r.minY) / r.height)
    }
    for kind in Annotation.selectionOrder {
      for var m in marks where m.kind == kind {
        let pad = kind == .arrow ? max(14, m.lineWidth * 3.6) + m.lineWidth : (kind == .counter ? max(16,m.lineWidth*4) : m.lineWidth)
        if kind.isText && !r.insetBy(dx:-0.001,dy:-0.001).contains(m.bounds.pixels(in:full.size)) {continue}
        guard m.bounds.pixels(in: full.size).insetBy(dx: -pad, dy: -pad).intersects(r) else {
          continue
        }
        m.points = m.points?.map(local)
        m.start = local(m.start)
        m.end = local(m.end)
        if kind == .highlight {
          // A filled rectangle can be clipped exactly; store a normal editor
          // highlight readable by previous v3 clients, without a grid phase.
          m.start = m.start.clamped
          m.end = m.end.clamped
          guard m.start.x != m.end.x, m.start.y != m.end.y else { continue }
        } else {
          m.selectionGrid = grid
        }
        result.captureScale = scale
        result.annotations.append(m)
      }
    }
    return result
  }
}
