import AppKit
import CaptureCore

extension SelectionChecks {
  /// Exercise the existing panel on synthetic pixels, never the system input queue.
  static func checkDirectInk(_ view: SelectionView, window: SelectionPanel, directory: URL) async throws -> [String] {
    let ink = view.ink
    func event(_ type: NSEvent.EventType, _ p: CGPoint, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: flags,
                         timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                         context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func hover(_ p: CGPoint) { view.mouseMoved(with: event(.mouseMoved, p)) }
    func drag(_ p: CGPoint, _ q: CGPoint, _ flags: NSEvent.ModifierFlags = []) {
      window.sendEvent(event(.leftMouseDown, p, flags))
      if p != q { window.sendEvent(event(.leftMouseDragged, q, flags)) }
      window.sendEvent(event(.leftMouseUp, q, flags))
    }
    func click(_ b: NSButton) {
      view.layoutSubtreeIfNeeded()
      let p = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: view)
      drag(p, p)
    }
    func key(_ letter: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
      let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                               context: nil, characters: letter, charactersIgnoringModifiers: letter,
                               isARepeat: false, keyCode: code)!
      if flags.isEmpty || !window.performKeyEquivalent(with: e) { window.sendEvent(e) }
    }
    func checkPoint(_ p: CaptureCore.UnitPoint, _ x: Double, _ y: Double) -> Bool {
      hypot(p.x * view.bounds.width - x, p.y * view.bounds.height - y) < 0.01
    }
    func save(_ name: String) throws {
      view.layoutSubtreeIfNeeded()
      window.displayIfNeeded()
      try snapshot(view, to: directory.appendingPathComponent(name))
    }
    func reset(_ size: CGSize, crop: CGRect) throws {
      view.resetSelection()
      view.setFrameSize(size)
      view.frozenFrame = try FrozenFrame(image: SampleImage.make(width: Int(size.width * 2), height: Int(size.height * 2)),
                                         pointSize: size)
      view.restoreRecordingSelection(crop, windowID: nil)
      view.selectTool(.arrow)
      view.layoutSubtreeIfNeeded()
    }
    let crop = CGRect(x: 80, y: 110, width: 720, height: 350)
    try reset(CGSize(width: 940, height: 660), crop: crop)
    let horizontal = CGPoint(x: 245, y: 200), crossing = CGPoint(x: 300, y: 200)
    drag(CGPoint(x: 180, y: 200), CGPoint(x: 420, y: 200))
    drag(CGPoint(x: 300, y: 140), CGPoint(x: 300, y: 290))
    try require(ink.marks.count == 2, "无法从空白连续画两支箭头")
    let original = ink.marks
    hover(crossing)
    try require(ink.hover?.index == 1 && ink.hover?.handle == nil && ink.selection.isEmpty, "交叉时悬停错选了底层箭头")
    try save("selection-arrow-hover.png")
    drag(crossing, CGPoint(x: 320, y: 220))
    try require(ink.tool == .arrow && ink.selected == 1 && ink.marks.count == 2 && ink.marks[0] == original[0] &&
                checkPoint(ink.marks[1].start, 320, 160) && checkPoint(ink.marks[1].end, 320, 310) &&
                view.rectangle == crop, "箭身直接拖动没有跟随悬停目标，或改变了绘图工具和选区")
    try require(!view.quickBar.reverse.isHidden && view.inkAppearanceValue?.target == .object(original[1].id),
                "直接拖动后未出现已选箭头属性和反向")
    try save("selection-arrow-selected.png")
    click(view.quickBar.reverse)
    try require(checkPoint(ink.marks[1].end, 320, 160) && checkPoint(ink.marks[1].start, 320, 310),
                "反向按钮未交换箭头两端")
    click(view.inkPanel.chip)
    try require(!view.inkPanel.isHidden, "未能打开端点拖动前的属性面板")
    let tip = CGPoint(x: 320, y: 160)
    hover(tip)
    try require(ink.hover?.index == 1 && ink.hover?.handle == 1, "属性面板打开时端点没有预告")
    drag(tip, CGPoint(x: 350, y: 360))
    try require(view.inkPanel.isHidden && ink.marks.count == 2 && checkPoint(ink.marks[1].start, 320, 310) &&
                checkPoint(ink.marks[1].end, 350, 360), "第一次拖动被属性面板吞掉，或端点越过起点失效")
    key("z", 6, .command)
    try require(checkPoint(ink.marks[1].end, 320, 160), "端点拖动产生多步撤销")
    key("d", 2, .command)
    try require(ink.marks.count == 3 && ink.selected == 2 && ink.marks[2].id != ink.marks[1].id &&
                checkPoint(ink.marks[2].end, 332, 172), "⌘D 未选中新副本，或没有避开原箭头")
    let parent = ink.marks[1], nextColor = ink.color
    click(view.quickBar.shortcuts[0])
    click(view.quickBar.shortcuts[1])
    try require(ink.marks[1] == parent && ink.marks[2].color.hex == "365BDD" && ink.color == nextColor,
                "修改副本污染原物或下一笔")
    drag(CGPoint(x: 150, y: 310), CGPoint(x: 250, y: 360))
    try require(ink.marks.count == 4 && ink.marks[3].color == nextColor &&
                view.inkAppearanceValue?.target == .pen(.arrow), "空白没有继续画或未回到下一笔")
    view.selectTool(.box)
    drag(CGPoint(x: 500, y: 150), CGPoint(x: 715, y: 360))
    let interior = CGPoint(x: 530, y: 185)
    hover(interior)
    try require(ink.hover == nil, "方框内部不应拦截落笔")
    drag(interior, CGPoint(x: 690, y: 270), .shift)
    try require(ink.marks.count == 6 && checkPoint(ink.marks[5].end, 615, 270), "框内画框或 Shift 等比绘制失效")
    let edge = CGPoint(x: 500, y: 260)
    hover(edge)
    try require(ink.hover?.index == 4, "方框边线未命中")
    let steps = ink.past.count
    drag(edge, edge)
    drag(horizontal, horizontal, .shift)
    try require(ink.selection == [0, 4] && ink.past.count == steps && view.inkPanel.chip.isHidden &&
                !view.quickBar.duplicate.isHidden && !view.quickBar.delete.isHidden, "Shift 扩选丢失或产生撤销步")
    try save("selection-ink-group.png")
    let group = view.inkState
    let far = CGPoint(x: 750, y: 400)
    drag(horizontal, far)
    try require(ink.marks.count == 6 && checkPoint(ink.marks[0].start, 265, 300) &&
                checkPoint(ink.marks[4].end, 800, 460) && ink.marks[5] == group.marks[5] &&
                ink.past.count == steps + 1, "组拖到边界后成员相互挤压或移动了其它对象")
    let moved = view.inkState
    key("z", 6, .command)
    try require(view.inkState == group, "一次撤销未还原整组和选中范围")
    key("z", 6, [.shift, .command])
    try require(view.inkState == moved, "重做组拖动失效")
    key("\u{7f}", 51)
    try require(ink.marks.count == 4 && ink.selection.isEmpty &&
                ink.marks == [moved.marks[1], moved.marks[2], moved.marks[3], moved.marks[5]], "删除没有仅作用于整组")
    key("z", 6, .command)
    try require(view.inkState == moved, "一次撤销没有还原整组删除")
    let anchor = CGPoint(x: 380, y: 300), dest = CGPoint(x: 355, y: 275)
    window.sendEvent(event(.leftMouseDown, anchor, .option))
    window.sendEvent(event(.leftMouseDragged, dest, .option))
    try require(ink.marks.count == 8 && view.toolbar.isHidden && view.quickBar.isHidden, "⌥ 拖动未创建组副本或浮条挡住手势")
    key("\u{1b}", 53)
    window.sendEvent(event(.leftMouseUp, dest))
    try require(view.inkState == moved && ink.past.count == steps + 1, "Esc 取消仍留下副本或撤销记录")
    drag(anchor, dest, .option)
    try require(ink.selection == [6, 7] && ink.marks.prefix(6).elementsEqual(moved.marks) &&
                Set(ink.marks.map(\.id)).count == 8 && checkPoint(ink.marks[6].start, 240, 275), "组副本修改原物或复用了身份")
    key("z", 6, .command)
    try require(view.inkState == moved, "⌥ 拖动不能整步撤销")
    ink.mask = .redact
    view.selectTool(.mask)
    hover(anchor)
    try require(ink.hover == nil, "遮挡模式错误提示能拖动箭头")
    drag(anchor, CGPoint(x: 495, y: 410))
    view.selectTool(.pen)
    drag(CGPoint(x: 440, y: 330), CGPoint(x: 555, y: 360))
    try require(ink.marks.prefix(6).elementsEqual(moved.marks) && ink.marks.suffix(2).map(\.kind) == [.redact, .pen] &&
                checkPoint(ink.marks[6].start, 380, 300), "画笔或遮挡没有优先绘制，意外移动了原标记")
    try reset(CGSize(width: 355, height: 420), crop: CGRect(x: 10, y: 90, width: 330, height: 178))
    let left = CGPoint(x: 10, y: 180), shaft = CGPoint(x: 100, y: 180)
    drag(left, CGPoint(x: 250, y: 180))
    view.selectTool(.move)
    hover(left)
    try require(ink.hover == nil, "未选中端点抢走选区手柄")
    drag(shaft, shaft)
    hover(left)
    let reverse = view.quickBar.reverse
    try require(ink.hover?.handle == 0 && !reverse.isHidden && view.quickBar.bounds.contains(reverse.frame) &&
                !reverse.convert(reverse.bounds, to: view).intersects(view.inkPanel.chip.frame) &&
                view.bounds.contains(view.quickBar.frame), "窄屏反向按钮冲突，或已选端点未优先于选区手柄")
    try save("selection-arrow-narrow.png")
    drag(left, CGPoint(x: 60, y: 135))
    try require(ink.marks.count == 1 && checkPoint(ink.marks[0].start, 60, 135) && view.rectangle.minX == 10,
                "选中后拖动端点意外改动选区")

    // Use real button hit regions, including the margins (a glyph-only target is not enough).
    let modeStrip = view.quickBar.modes
    func choose(_ command: InkModeStrip.Command) throws {
      view.layoutSubtreeIfNeeded()
      guard let button = modeStrip.button(command), !button.isHiddenOrHasHiddenAncestor else {
        throw DeveloperChecks.CheckFailure("未找到标注操作：\(command)")
      }
      try require(view.bounds.contains(view.quickBar.frame) && !view.quickBar.frame.intersects(view.toolbar.frame)
                    && view.quickBar.bounds.contains(modeStrip.frame), "标注二级条超出画面或覆盖主操作")
      for (x,y) in [(2.0, 0.0), (-2.0, 0.0), (0.0, 2.0), (0.0,-2.0), (0.0, 0.0)] {
        let p = button.convert(CGPoint(x:x == 0 ? button.bounds.midX : (x > 0 ? x : button.bounds.maxX+x),
                                       y:y == 0 ? button.bounds.midY : (y > 0 ? y : button.bounds.maxY+y)),
                               to:modeStrip)
        try require(modeStrip.bounds.contains(p) && modeStrip.hitTest(modeStrip.convert(p,to:view.quickBar)) === button,
                    "标注按钮目标偏移：\(command)")
      }
      click(button)
    }
    try reset(CGSize(width:940, height:660),crop:crop)
    let buttonFrame = view.toolbar.confirm.frame
    let oldColor = ink.color, oldHighlight = ink.highlighter
    click(view.toolbar.inkButtons[SelectionInk.Tool.highlight.rawValue])
    try choose(.kind(.spotlight))
    drag(CGPoint(x:182,y:153), CGPoint(x:590,y:360))
    try require(ink.marks.map(\.kind) == [.spotlight] && view.inkPanel.chip.isHidden, "聚光效果或属性折叠失效")
    try save("selection-spotlight.png")
    try choose(.kind(.highlight))
    drag(CGPoint(x:228,y:282), CGPoint(x:348,y:307))
    try require(ink.marks.map(\.kind) == [.spotlight,.highlight] && ink.marks.last?.color == oldHighlight &&
                ink.color == oldColor, "切回荧光笔丢失颜色或影响线条")
    let textButton = view.toolbar.inkButtons[SelectionInk.Tool.text.rawValue]
    click(textButton)
    try choose(.kind(.callout))
    let pinPoint = CGPoint(x:465,y:220)
    drag(pinPoint,pinPoint)
    guard let entry = view.draft else { throw DeveloperChecks.CheckFailure("添加标签没有进入文字编辑") }
    entry.setMarkedText("定位", selectedRange:NSRange(location:2,length:0),
                        replacementRange:NSRange(location:NSNotFound,length:0))
    try require(entry.hasMarkedText() && !view.finishText() && view.draft === entry && ink.marks.count == 2,
                "输入法仍在组字时提交了定位标签")
    entry.unmarkText()
    entry.string = "检查这里"
    key("\r",36)
    try require(ink.selected == 2 && ink.marks.last?.kind == .callout && ink.marks.last?.text == "检查这里",
                "标签确认未保持选中状态")
    try choose(.flip)
    try require(ink.marks[2].labelOnLeft == true &&
                abs(ink.marks[2].end.x*view.bounds.width-pinPoint.x) < 0.01,
                "翻向时丢失定位点")
    try require(modeStrip.frame.midY == view.quickBar.bounds.midY &&
                !modeStrip.frame.intersects(view.inkPanel.chip.convert(view.inkPanel.chip.bounds, to:view.quickBar)),
                "翻向未落在标签属性行或遮住外观按钮")
    try save("selection-callout.png")
    click(textButton)
    try choose(.kind(.watermark))
    try choose(.opacity(0.25))
    click(view.quickBar.shortcuts[2])
    let stamp = CGPoint(x:301,y:320)
    drag(stamp,stamp)
    guard let input = view.draft else { throw DeveloperChecks.CheckFailure("水印没有进入文字编辑") }
    input.string = "Capture · 内部预览"
    key("\r",36)
    try require(ink.selected == 3 && ink.marks.last?.kind == .watermark &&
                ink.marks.last?.opacity == 0.25 && ink.marks.last?.color.hex == "233239",
                "水印未应用内容、颜色或不透明度")
    try choose(.opacity(0.75))
    try require(ink.marks[3].opacity == 0.75 && ink.opacity == 0.25 &&
                view.toolbar.confirm.frame == buttonFrame, "水印对象污染下一笔，或工具条主操作偏移")
    try save("selection-watermark.png")
    key("z",6,.command)
    try require(ink.marks.count == 4 && ink.marks[3].opacity == 0.25, "不透明度更改不能单独撤销")
    try reset(CGSize(width:355,height:420), crop:CGRect(x:10,y:205,width:330,height:178))
    click(view.toolbar.inkButtons[SelectionInk.Tool.mask.rawValue])
    try choose(.kind(.redact))
    try choose(.brush(true))
    try choose(.width(36))
    let a = CGPoint(x:75,y:240), b = CGPoint(x:193,y:240)
    drag(a,b)
    try choose(.kind(.blur))
    try choose(.width(10))
    try choose(.blur(24))
    drag(CGPoint(x:31,y:295), CGPoint(x:196,y:295))
    try require(ink.marks.map(\.kind) == [.redact,.blur] && ink.marks.allSatisfy(\.isBrush)
                && ink.marks.map(\.lineWidth) == [72,20] && ink.marks[1].blurRadius == 24 &&
                modeStrip.button(.privacy)?.isHiddenOrHasHiddenAncestor == false,
                "在窄选区涂抹时未区分实心与模糊、笔宽或强度")
    // Force the native view's first paint; NSWindow can defer a layer-backed
    // child even after clearing its dirty flag. That paint starts the filter.
    view.display()
    let blurred = await ink.blurPreview.waitForImage(radius:24)
    try require(blurred, "模糊预览仍为占位遮挡或滤镜未完成")
    view.display()
    try save("selection-brush-narrow.png")
    // This stroke crosses the sample's dark title. A solid placeholder and
    // unfiltered original would both fail this actual rendered-pixel check.
    guard let frame = view.frozenFrame else { throw DeveloperChecks.CheckFailure("窄屏测试缺少冻结图") }
    func minRed(_ image: CGImage) throws -> UInt8 {
      let factor = Double(image.width)/view.bounds.width
      let stripe = CGRect(x:42, y:293, width:136, height:4).applying(.init(scaleX:factor,y:factor)).integral
      guard let crop = image.cropping(to:stripe),
            let context = CGContext(data:nil, width:crop.width, height:crop.height, bitsPerComponent:8,
                                    bytesPerRow:crop.width*4, space:CGColorSpace(name:CGColorSpace.sRGB)!,
                                    bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue),
            let bytes = context.data?.assumingMemoryBound(to:UInt8.self) else {
        throw DeveloperChecks.CheckFailure("无法读取遮挡实绘像素")
      }
      context.draw(crop,in:CGRect(x:0,y:0,width:crop.width,height:crop.height))
      return stride(from:0,to:crop.width*crop.height*4,by:4).lazy.map { bytes[$0] }.min()!
    }
    let actual = try StyleCompositor.decode(Data(contentsOf:directory.appendingPathComponent("selection-brush-narrow.png")))
    let from = try minRed(frame.image), to = try minRed(actual)
    try require(from < 130 && to > from + 40, "模糊未实际覆盖笔刷区域，最暗像素从 \(from) 到 \(to)")
    click(view.toolbar.inkButtons[SelectionInk.Tool.move.rawValue])
    let mid = CGPoint(x:145,y:295)
    drag(mid,mid)
    try require(ink.selected == 1 && modeStrip.button(.brush(false)) == nil, "选中的遮挡不应被二级面板转成矩形")
    try choose(.blur(6))
    try require(ink.marks[1].blurRadius == 6 && ink.blurRadius == 24, "调整已画模糊改变下一笔强度")
    let stroke = ink.marks[1].points
    try choose(.kind(.pixelate))
    try require(ink.marks[1].kind == .pixelate && ink.marks[1].blurRadius == nil && ink.marks[1].points == stroke,
                "马赛克切换后丢失路径或残留模糊参数")
    try choose(.kind(.redact))
    try require(ink.marks[1].kind == .redact && ink.marks[1].points == stroke &&
                ink.marks[0].lineWidth == 72, "实心遮挡转换污染先前路径")

    // One 4K source, alternating hit/miss and a continuous 30-event drag.
    // Timings include AppKit dispatch/layout/paint but not the display server.
    let size = CGSize(width: 1920, height: 1080)
    window.setContentSize(size)
    try reset(size, crop: CGRect(x: 100, y: 100, width: 1180, height: 640))
    let start = CGPoint(x: 320, y: 300)
    drag(CGPoint(x: 180, y: 300), CGPoint(x: 700, y: 300))
    hover(CGPoint(x: 320, y: 360))
    view.display()
    var draws = 0
    ink.onDraw = { draws += 1 }
    defer { ink.onDraw = nil }
    func measure(_ action: () -> Void) throws -> Double {
      let before = draws
      let time = DispatchTime.now().uptimeNanoseconds
      action()
      view.layoutSubtreeIfNeeded()
      view.display()
      let elapsed = Double(DispatchTime.now().uptimeNanoseconds - time) / 1_000_000
      try require(draws > before, "选区输入后未实际重绘")
      return elapsed
    }
    var hoverMS = [Double](), dragMS = [Double]()
    for i in 0..<30 {
      let inside = i.isMultiple(of: 2)
      let p = CGPoint(x: 320 + i, y: inside ? 300 : 322)
      hoverMS.append(try measure { hover(p) })
      try require((inside ? ink.hover?.index == 0 : ink.hover == nil) && !view.needsDisplay, "4K 连续悬停没有命中或绘制")
    }
    window.sendEvent(event(.leftMouseDown, start))
    for i in 1...30 {
      let p = CGPoint(x: 320 + i * 4, y: 300 + i * 2)
      dragMS.append(try measure { window.sendEvent(event(.leftMouseDragged, p)) })
      try require(ink.marks.count == 1 && checkPoint(ink.marks[0].start, 180 + Double(i * 4), 300 + Double(i * 2)) &&
                  !view.needsDisplay, "4K 连续拖动丢失或没有绘制")
    }
    window.sendEvent(event(.leftMouseUp, CGPoint(x: 440, y: 360)))
    let report: [String: Any] = ["sourcePixels": [3840, 2160], "hoverMS": hoverMS, "dragMS": dragMS,
                                "nativeDraws": draws, "inputMode": "local-mouse-events", "hoverRoute": "mouseMoved", "dragRoute": "sendEvent"]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      .write(to: directory.appendingPathComponent("selection-interactions.json"), options: .atomic)
    return ["selection-ink-crossing-hover-drag", "selection-ink-reverse-tip-first-drag",
            "selection-ink-duplicate-and-next", "selection-ink-nested-square", "selection-ink-group-transactions",
            "selection-ink-option-cancel", "selection-ink-mask-priority", "selection-ink-narrow-handle-priority",
            "selection-ink-4k-continuous", "selection-effects-modes", "selection-callout-watermark",
            "selection-brush-strength", "selection-effects-narrow"]
  }
}
