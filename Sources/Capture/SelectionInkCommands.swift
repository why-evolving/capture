import AppKit
import CaptureCore

extension SelectionView {
  var selectedExtent: CGRect {
    ink.selection.reduce(CGRect.null) { $0.union(ink.marks[$1].bounds.pixels(in: bounds.size)) }
  }

  /// Apply one delta to all members. Never clamp objects independently, which
  /// would collapse the group at an edge. A previously cropped mark can move in.
  func translateInk(from source: [Annotation], members: [Int], extent: CGRect, by delta: CGPoint) {
    let dx = min(max(0, rectangle.maxX - extent.maxX), max(min(0, rectangle.minX - extent.minX), delta.x))
    let dy = min(max(0, rectangle.maxY - extent.maxY), max(min(0, rectangle.minY - extent.minY), delta.y))
    for (src, dest) in zip(members, ink.selection.sorted()) {
      var mark = source[src]
      mark.id = ink.marks[dest].id
      mark.move(dx: dx / bounds.width, dy: dy / bounds.height)
      ink.marks[dest] = mark
    }
  }

  /// Both ⌘D and ⌥-drag allocate identities only once, preserving drawing order.
  func copyInk(_ members: [Int]) -> Bool {
    let start = ink.marks.count
    guard start + members.count <= 500 else {
      outputError = "最多 500 个标记，无法创建副本"
      return false
    }
    for i in members {
      var mark = ink.marks[i]
      mark.id = UUID()
      ink.marks.append(mark)
    }
    ink.selection = Set(start..<ink.marks.count)
    return true
  }

  var canReverseArrow: Bool { ink.selected.map { ink.marks[$0].kind == .arrow } ?? false }

  private func changeSelection(_ change: () -> Void) {
    guard inkEnabled, ready, !ink.selection.isEmpty, ink.stroke == nil, draft == nil,
          cancelRecognition == nil, task == .image else { return }
    outputError = nil
    ink.before = inkState
    change()
    recordInkStep()
    refresh()
    window?.makeFirstResponder(self)
  }

  @objc func reverseArrow() {
    guard canReverseArrow, let i = ink.selected else { return }
    changeSelection {
      let start = ink.marks[i].start
      ink.marks[i].start = ink.marks[i].end
      ink.marks[i].end = start
    }
  }

  @objc func duplicateInk() {
    changeSelection {
      let source = ink.marks, members = ink.selection.sorted(), extent = selectedExtent
      guard copyInk(members) else { return }
      let offset = CGPoint(x: extent.maxX + 12 <= rectangle.maxX ? 12 : -12,
                           y: extent.maxY + 12 <= rectangle.maxY ? 12 : -12)
      translateInk(from: source, members: members, extent: extent, by: offset)
    }
  }

  @objc func deleteInk() {
    changeSelection {
      for i in ink.selection.sorted(by: >) { ink.marks.remove(at: i) }
      ink.selection.removeAll()
    }
  }
}
