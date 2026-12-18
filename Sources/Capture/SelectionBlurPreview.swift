import AppKit
import CaptureCore

/// Each strength reuses the frozen crop, never pixels outside it. Only the
/// mask's path changes while dragging. Until a filter succeeds we draw solid.
@MainActor
final class SelectionBlurPreview {
  private var crop = CGRect.null
  private var source: CGImage?
  private var images: [Double: CGImage] = [:]
  private var tasks: [Double: Task<Void, Never>] = [:]
  deinit { for task in tasks.values { task.cancel() } }

  func waitForImage(radius: Double) async -> Bool {
    await tasks[radius]?.value
    return images[radius] != nil
  }

  func draw(frame: FrozenFrame, crop: CGRect, radius: Double, in view: SelectionView) -> Bool {
    if self.crop != crop || source !== frame.image {
      self.crop = crop
      source = frame.image
      for task in tasks.values { task.cancel() }
      images.removeAll()
      tasks.removeAll()
    }
    if let image = images[radius] {
      let pixels = SelectionGeometry.pixelRectangle(for: crop, backingScale: frame.scale)
      let r = pixels.applying(.init(scaleX: 1/frame.scale, y: 1/frame.scale))
      NSGraphicsContext.current?.imageInterpolation = .none
      NSImage(cgImage:image, size:r.size).draw(in:r, from:.zero, operation:.copy, fraction:1,
                                               respectFlipped:true, hints:nil)
      return true
    } else if tasks[radius] == nil {
      tasks[radius] = Task { [weak self, weak view] in
        do {
          // Don't continuously re-encode intermediate crops during a resize.
          try await Task.sleep(for:.milliseconds(35))
          let worker = Task.detached(priority:.userInitiated) {
            try EditedImageRenderer.blurred(frame.cropped(to:crop), radius:radius)
          }
          let image = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
          try Task.checkCancellation()
          self?.images[radius] = image
          view?.needsDisplay = true
        } catch {
          guard !Task.isCancelled else { return }
          view?.outputError = "模糊预览失败，当前显示实色；请改用实心遮挡"
          view?.needsDisplay = true
        }
      }
    }
    return false
  }
}
