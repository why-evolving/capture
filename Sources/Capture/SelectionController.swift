import AppKit
import CaptureCore

struct SelectionAppearance: Equatable {
    var style: CaptureStyle
    var enabled: Bool
    var name: String
    var presetID: String?
    var choice: AppStore.PresetChoice?
}

enum SelectionAction { case copy, save, recognize, inspect, pin, scroll, recordArea, recordGIF, privacy }
enum SelectionIssue: LocalizedError {
    case emptyText, tooManyResults, pinLimit, pinBusy
    var errorDescription: String? {
        switch self {
        case .tooManyResults: return "结果过多，请缩小选区后重试。"
        case .emptyText: return "未识别到文字或二维码，调整范围后重试"
        case .pinLimit: return "最多同时置顶 8 张图片，请先关闭一张。"
        case .pinBusy: return "正在置顶另一张图片，请稍后重试"
        }
    }
}
struct ScreenSelection {
    let displayID: CGDirectDisplayID
    let rectangle: CGRect
    let scale: Double
    let screen: NSScreen
    var windowID: CGWindowID? = nil
    var appearance: SelectionAppearance? = nil
    var frozenFrame: FrozenFrame? = nil
    var marks: [Annotation] = []
    var intent:SelectionAction = .copy
    func hasOriginalDisplay(_ screens: [NSScreen], originalFrame: CGRect) -> Bool {
        screens.contains {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID &&
                $0.frame == originalFrame && $0.backingScaleFactor == scale &&
                CGRect(origin:.zero, size:$0.frame.size).contains(rectangle)
        }
    }
    var withoutFrame: ScreenSelection { var copy = self; copy.frozenFrame = nil; copy.marks = []; copy.intent = .copy; return copy }
}

@MainActor
final class SelectionController {
    private var panels: [NSPanel] = []
    private var activeRecordingPanel: NSPanel?
    private var completion: ((ScreenSelection?) -> Void)?
    private var submission: Task<Void,Never>?
    private var submitMarked: ((ScreenSelection) async throws -> Void)?
    private var clipboard: NSPasteboard = .general
    private var displayObserver: NSObjectProtocol?
    var isSelecting: Bool { !panels.isEmpty }

    func begin(windows: [CaptureWindow] = [], windowMode: Bool = false, adjustable: Bool = false,
               presets: [StylePreset] = [], appearance: SelectionAppearance? = nil, confirmTitle: String = "复制截图",
               frames: [CGDirectDisplayID: FrozenFrame] = [:], markup: Bool = false, recording: Bool = false,
               externalRecordingControls: Bool = false, initialSelection: ScreenSelection? = nil,
               onGeometryChange: ((NSScreen, CGRect, Bool, Bool, Bool) -> Void)? = nil,
               onRecordingModeChange: ((Bool) -> Void)? = nil,
               clipboard: NSPasteboard = .general, switchToRecording: (() -> Void)? = nil,
               fixedSize: CapturePixelSize? = nil, onFixedSize: ((CapturePixelSize?) -> Void)? = nil,
               stagePreset: ((String) -> AppStore.PresetChoice?)? = nil,
               submitMarked: ((ScreenSelection) async throws -> Void)? = nil,
               completion: @escaping (ScreenSelection?) -> Void) {
        guard !isSelecting else { return }
        self.completion = completion; self.submitMarked = submitMarked; self.clipboard = clipboard
        if !frames.isEmpty && NSScreen.screens.contains(where: { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                  let frame = frames[id.uint32Value] else { return true }
            return frame.pointSize != screen.frame.size
        }) { finish(nil); return }
        displayObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.finish(nil) } }
        for screen in NSScreen.screens {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.setFrame(screen.frame, display: false)
            panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
            panel.level = .screenSaver; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.scale = screen.backingScaleFactor
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                view.frozenFrame = frames[number.uint32Value]
            }
            let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
            let display = CGRect(x: screen.frame.minX, y: primaryTop - screen.frame.maxY,
                                 width: screen.frame.width, height: screen.frame.height)
            if markup && !recording {
                view.windows = windows.compactMap { $0.visiblePart(on: display) }
            } else {
                view.windows = windows.map {
                    CaptureWindow(id: $0.id, title: $0.title,
                                  frame: $0.frame.offsetBy(dx: -display.minX, dy: -display.minY))
                }
            }
            view.allowsMarkup = markup; view.windowMode = windowMode; view.adjustable = adjustable; view.recordingSelection = recording; view.externalRecordingControls = externalRecordingControls
            view.onGeometryChange = { [weak screen] rect, ready, dragging, windowMode in
                guard let screen else { return }; onGeometryChange?(screen,rect,ready,dragging,windowMode)
            }
            view.colorBoard = clipboard
            view.fixedSize = fixedSize
            view.onFixedSize = { [weak self] size in
                self?.views.forEach { $0.fixedSize = size }
                onFixedSize?(size)
            }
            view.stagePreset = stagePreset
            view.configureStyles(presets: presets, appearance: appearance, confirmTitle: confirmTitle)
            view.onActivate = { [weak self, weak view] in
                self?.activeRecordingPanel = view?.window as? NSPanel
                self?.views.filter { $0 !== view }.forEach { other in
                    other.resetSelection()
                    if other.inkEnabled { other.taskBar.isHidden = true }
                }
            }
            view.canPreview = { [weak self] in
                guard let self, self.submission == nil else { return false }
                return !self.panels.contains { ($0.contentView as? SelectionView)?.ready == true }
            }
            view.onTask = { [weak self] task in
                guard let self, self.submission == nil, !self.views.contains(where: { $0.ready }) else { return }
                if task == .recording {
                    guard let switchToRecording else { return }
                    guard !self.views.contains(where: { $0.ink.pendingReselect != nil }) else { return }
                    self.finish(nil)
                    switchToRecording()
                } else {
                    self.views.forEach { $0.setTask(task) }
                }
            }
            view.onTogglePreview = { [weak self] enabled in
                self?.views.forEach { $0.setWindowPreview(enabled) }
            }
            view.onToggleWindowMode = { [weak self] mode in
                self?.views.forEach { $0.windowMode = mode; $0.resetSelection() }; onRecordingModeChange?(mode)
            }
            view.onAppearanceChange = { [weak self] appearance in self?.views.forEach { $0.setAppearance(appearance) } }
            // Native menus use a lower window level than the screen overlay. Lower
            // only while tracking so the menu remains visible, including submenus.
            view.onMenuTracking = { [weak self] tracking in self?.panels.forEach { $0.level = tracking ? .statusBar : .screenSaver } }
            view.onWindow = { [weak self, weak screen, weak view] window in
                guard let screen, let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { self?.finish(nil); return }
                self?.submit(ScreenSelection(displayID: number.uint32Value, rectangle: window.frame, scale: screen.backingScaleFactor,
                                             screen: screen, windowID: window.id, appearance: view?.outputAppearance, frozenFrame: frames[number.uint32Value], marks: view?.ink.marks ?? [], intent:view?.intent ?? .copy))
            }
            view.onFinish = { [weak self, weak screen, weak view] rect in
                guard let screen, let rect,
                      let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { self?.finish(nil); return }
                self?.submit(ScreenSelection(displayID: number.uint32Value, rectangle: rect, scale: screen.backingScaleFactor,
                                             screen: screen, appearance: view?.outputAppearance, frozenFrame: frames[number.uint32Value], marks: view?.ink.marks ?? [], intent:view?.intent ?? .copy))
            }
            panel.contentView = view; panels.append(panel)
            view.refreshWindowPreview()
            panel.orderFrontRegardless()
            if let initialSelection, initialSelection.displayID == (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                view.restoreRecordingSelection(initialSelection.rectangle,windowID:initialSelection.windowID)
            }
        }
        let screenAtMouse = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let active = panels.first { $0.screen == initialSelection?.screen } ?? panels.first { $0.screen == screenAtMouse } ?? panels.first
        activeRecordingPanel = active
        active?.makeKey()
        if let view = active?.contentView { active?.makeFirstResponder(view); (view as? SelectionView)?.publishGeometry() }
        if panels.isEmpty { finish(nil) }
    }
    private var views: [SelectionView] { panels.compactMap { $0.contentView as? SelectionView } }
    func cancel() { finish(nil) }
    func updateRecordingAdjustment(_ enabled: Bool) { views.forEach { $0.adjustable = enabled } }
    func updateRecordingMode(window: Bool) {
        views.forEach { $0.windowMode = window; $0.resetSelection() }; activateRecordingSelection()
    }
    func activateRecordingSelection() {
        let active = activeRecordingPanel ?? panels.first(where: { $0.isKeyWindow }) ?? panels.first
        active?.makeKey(); if let view=active?.contentView as? SelectionView { active?.makeFirstResponder(view); view.publishGeometry() }
    }
    func selectRecordingDisplay(_ screen: NSScreen) {
        for view in views {
            if view.window?.screen == screen { activeRecordingPanel = view.window as? NSPanel; view.windowMode = false; view.restoreRecordingSelection(view.bounds,windowID:nil); view.window?.makeKey(); view.window?.makeFirstResponder(view) }
            else { view.resetSelection() }
        }
        activateRecordingSelection()
    }
    func confirmRecordingSelection() { views.first(where: { $0.ready })?.confirmSelection() }
    func setRecordingMenuTracking(_ tracking: Bool) { panels.forEach { $0.level = tracking ? .statusBar : .screenSaver }; if !tracking { activateRecordingSelection() } }
    private func submit(_ result:ScreenSelection) {
        guard submission == nil else { return }
        if [.scroll, .recordArea, .recordGIF].contains(result.intent) {
            guard result.marks.isEmpty else { return }
            finish(result)
            return
        }
        guard !result.marks.isEmpty || result.intent != .copy || views.contains(where: { $0.ready && $0.inkEnabled }),let submitMarked else { finish(result);return }
        if result.intent == .recognize || result.intent == .inspect {
            for view in views {
                view.cancelRecognition = { [weak self] in
                    self?.submission?.cancel()
                    self?.restore(result)
                }
                view.outputError=nil
                view.taskBar.isHidden=true;view.toolbar.isHidden=true;view.hideLens();view.hideBadge();view.hideInkControls();view.needsDisplay=true
                view.window?.defaultButtonCell=nil;view.window?.makeFirstResponder(view)
            }
        } else { panels.forEach { $0.orderOut(nil) } }
        submission=Task { [weak self] in
            do {
                try Task.checkCancellation()
                if result.intent == .inspect || result.intent == .recognize {
                    let content = try await result.recognizeCrop()
                    guard !content.lines.isEmpty || !content.symbols.isEmpty else { throw SelectionIssue.emptyText }
                    guard let self, let view = self.views.first(where: { $0.ready && $0.window?.screen == result.screen }) else { throw CancellationError() }
                    try Task.checkCancellation()
                    if result.intent == .recognize && !content.text.isEmpty {
                        try copySelectionText(content.text, to: self.clipboard)
                        self.finish(nil)
                        return
                    }
                    let scale = result.frozenFrame?.scale ?? result.scale
                    let crop = SelectionGeometry.pixelRectangle(for: result.rectangle, backingScale: scale)
                        .applying(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
                    let reader = SelectionReader(content: content, crop: crop, area: view.bounds, clipboard: self.clipboard)
                    reader.onClose = view.cancelRecognition
                    reader.onCopied = { [weak self] in self?.finish(nil) }
                    view.showReader(reader)
                    return
                }
                try await submitMarked(result)
                try Task.checkCancellation()
                self?.finish(nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.restore(result,error:error)
            }
        }
    }
    private func restore(_ result:ScreenSelection,error:Error?=nil) {
        submission=nil
        for view in views {
            view.cancelRecognition=nil;view.outputError=nil;view.refresh()
            view.window?.orderFrontRegardless()
            if view.window?.screen == result.screen {
                if let error, !(error is CancellationError) {
                    switch result.intent {
                    case .save: view.outputError="保存失败，请换个位置后按 ⌘S 重试"
                    case .privacy, .copy: view.outputError="复制失败 · "+error.localizedDescription
                    case .pin: view.outputError = "置顶失败 · " + error.localizedDescription
                    case .scroll, .recordArea, .recordGIF: break
                    case .inspect: view.outputError = error is SelectionIssue ? error.localizedDescription : "提取失败，请调整选区后重试"
                    case .recognize: view.outputError=error is SelectionIssue ? error.localizedDescription : "文字提取或复制失败，请按 ⇧⌘C 重试"
                    }
                }
                view.window?.makeKey();view.window?.makeFirstResponder(view)
            }
        }
    }
    private func finish(_ result: ScreenSelection?) {
        guard completion != nil else { return }
        if let displayObserver { NotificationCenter.default.removeObserver(displayObserver); self.displayObserver = nil }
        submission?.cancel();submission=nil;submitMarked=nil
        let callback = completion; completion = nil
        for panel in panels {
            if let view = panel.contentView as? SelectionView {
                view.stopStylePreview()
                view.sizePanel?.stopFit()
                if view.cancelRecognition != nil { view.cancelRecognition = nil }
            }
            panel.orderOut(nil); panel.close()
        }
        panels.removeAll(); activeRecordingPanel = nil; callback?(result)
    }
}

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        (contentView as? SelectionView)?.interruptPan()
        super.resignKey()
    }
    override var canBecomeMain: Bool { false }
}

final class SelectionView: NSView, NSMenuDelegate {
    var frozenFrame: FrozenFrame? {
        didSet { frozenImage = frozenFrame.map { NSImage(cgImage: $0.image, size: $0.pointSize) }; needsDisplay = true }
    }
    var outputError: String?
    private lazy var cancelOCR:CapturePanelButton = {
        let button=CapturePanelButton(caption:"正在提取文字  ·  取消 (Esc)",target:self,action:#selector(stopOCR))
        button.frame=CGRect(x:(bounds.width-210)/2,y:24,width:210,height:36)
        addSubview(button)
        return button
    }()
    @objc private func stopOCR() { cancelRecognition?() }
    var cancelRecognition:(()->Void)? {
        didSet {
            cancelOCR.isHidden = cancelRecognition == nil
            if cancelRecognition == nil { reader?.invalidate(); reader = nil }
        }
    }
    private(set) var reader: SelectionReader?
    func showReader(_ panel: SelectionReader) {
        reader = panel
        cancelOCR.isHidden = true
        panel.onMask = { [weak self, weak panel] region in
            guard let self, let panel, self.reader === panel, self.ink.marks.count < 500,
                  let mask = self.frozenFrame?.recognitionMask(region, in: self.rectangle) else { return false }
            self.cancelRecognition?()
            self.ink.before = self.inkState
            self.ink.marks.append(mask)
            self.recordInkStep()
            self.selectTool(.move)
            return true
        }
        addSubview(panel.map)
        addSubview(panel)
        panel.begin()
    }

    var onTask: ((SelectionTask) -> Void)?
    private(set) var task: SelectionTask = .image
    private var taskBarHidden = false
    private var scrollOrigin: SelectionInk.Snapshot?
    lazy var taskBar: SelectionTaskBar = {
        let bar = SelectionTaskBar(frame: .zero)
        for button in bar.buttons { button.target = self; button.action = #selector(chooseTask(_:)) }
        bar.start.target = self; bar.start.action = #selector(confirmSelection)
        bar.back.target = self; bar.back.action = #selector(backToImage)
        addSubview(bar)
        return bar
    }()
    @objc private func chooseTask(_ sender: NSButton) {
        guard let next = SelectionTask(rawValue: sender.tag), !ready, ink.pendingReselect == nil, cancelRecognition == nil else { return }
        window?.makeKey(); window?.makeFirstResponder(self)
        if let onTask { onTask(next) } else { setTask(next) }
    }
    fileprivate func setTask(_ next: SelectionTask) {
        guard inkEnabled, !ready, next != .recording else { return }
        task = next
        taskBarHidden = false
        refresh()
        refreshWindowPreview()
    }
    @objc func readText() { performIntent(.inspect) }
    @objc func pinCrop() { performIntent(.pin) }
    @objc func stageScroll() {
        guard ready, inkEnabled, task == .image, gesture == nil, draft == nil, cancelRecognition == nil else { return }
        guard ink.marks.isEmpty else {
            outputError = "长截图不能沿用标记或遮挡，请先撤销标记"
            needsDisplay = true
            return
        }
        if styleInspectorOpen { closeStyleInspector(); if styleInspectorOpen { return } }
        if !inkPanel.isHidden { guard inkPanel.commitInput() else { return }; closeInkPanel() }
        outputError = nil
        scrollOrigin = inkState
        task = .scroll
        ink.tool = .move
        refresh()
        window?.makeFirstResponder(self)
    }
    @objc private func backToImage() {
        task = .image
        outputError = nil
        if let origin = scrollOrigin { scrollOrigin = nil; ink.before = nil; applyInkState(origin) }
        else { refresh() }
        window?.makeFirstResponder(self)
    }
    private func completeRange() {
        if task == .text {
            task = .image
            refresh()
            readText()
        } else {
            if task == .scroll { scrollOrigin = inkState }
            refresh()
        }
    }
    var intent:SelectionAction = .copy
    func performIntent(_ action:SelectionAction) {
        guard inkEnabled, task == .image, cancelRecognition == nil, draft == nil else {return}
        intent=action
        defer {intent = .copy}
        confirmSelection()
    }
    var allowsMarkup = false
    let ink = SelectionInk()
    var draft: SelectionText?
    lazy var quickBar: InkQuickBar = {
        let bar = InkQuickBar(panel:inkPanel)
        bar.onMask = { [weak self] kind in self?.setMask(kind) }
        bar.reverse.target = self; bar.reverse.action = #selector(reverseArrow)
        bar.duplicate.target = self; bar.duplicate.action = #selector(duplicateInk)
        bar.delete.target = self; bar.delete.action = #selector(deleteInk)
        addSubview(bar,positioned:.below,relativeTo:inkPanel.chip)
        return bar
    }()
    var groupingInk = false
    lazy var inkPanel: InkAppearancePanel = {
        let p = InkAppearancePanel()
        p.chip.target = self; p.chip.action = #selector(toggleInkPanel)
        p.onChange = { [weak self] target, change in self?.setInkAppearance(target, change) }
        p.onClose = { [weak self] in self?.closeInkPanel(focus: true) }
        p.slider.onEditingChanged = { [weak self] active in self?.groupInk(active) }
        addSubview(p.chip); addSubview(p); return p
    }()
    private var frozenImage: NSImage?
    var scale = 1.0
    var windows: [CaptureWindow] = []
    var windowMode = false
    var adjustable = false
    var recordingSelection = false
    var externalRecordingControls = false
    var onGeometryChange: ((CGRect, Bool, Bool, Bool) -> Void)?
    func publishGeometry(dragging: Bool = false) { onGeometryChange?(rectangle, ready, dragging, windowMode) }
    func restoreRecordingSelection(_ rect: CGRect, windowID: CGWindowID?) {
        guard !rect.isEmpty, bounds.contains(rect) else { return }
        selectedWindow = windowID.flatMap { id in windows.first { $0.id == id } }
        rectangle = selectedWindow?.frame.intersection(bounds) ?? rect; ready = true; refresh()
    }
    var onActivate: (() -> Void)?
    var onToggleWindowMode: ((Bool) -> Void)?
    var stagePreset: ((String) -> AppStore.PresetChoice?)?
    var onAppearanceChange: ((SelectionAppearance) -> Void)?
    var onMenuTracking: ((Bool) -> Void)?
    var onWindow: ((CaptureWindow) -> Void)?
    var onFinish: ((CGRect?) -> Void)?
    private(set) var outputAppearance: SelectionAppearance?
    private(set) var rectangle = CGRect.zero
    private(set) var ready = false
    private(set) var hoveredWindow: CaptureWindow?
    fileprivate var canPreview: (() -> Bool)?
    fileprivate var onTogglePreview: ((Bool) -> Void)?
    private var previewEnabled = true
    private var hoverTracking: NSTrackingArea?
    private var previewing: Bool { inkEnabled && !ready && hoveredWindow != nil }
    private var hoverPoint = CGPoint.zero
    private var selectedWindow: CaptureWindow?
    private var presets: [StylePreset] = []
    private var initialAppearance: SelectionAppearance?
    private(set) var styleInspectorOpen = false
    private var previewTask: Task<Void, Never>?
    private var previewRevision = 0
    private var previewRequest: PreviewRequest?
    private struct PreviewRequest: Equatable { let rectangle: CGRect; let appearance: SelectionAppearance; let marks: [Annotation] }
    var fixedSize: CapturePixelSize?
    var onFixedSize: ((CapturePixelSize?) -> Void)?
    var colorBoard = NSPasteboard.general
    let lens = PixelLens()
    var sizePanel: PixelSizePanel?
    private var manualToolbar: CGPoint?
    private var gesture: Gesture?
    private enum Gesture {
        case pending(CGPoint, CaptureWindow?)
        case create(SelectionCreation)
        case move(CGRect, CGPoint)
        case resize(CGRect, CGPoint, SelectionHandle)
    }
    private(set) lazy var toolbar: SelectionToolbar = {
        let toolbar = SelectionToolbar()
        toolbar.isHidden = true
        toolbar.grip.onMove = { [weak self] p in self?.moveToolbar(to: p) }
        for button in toolbar.inkButtons { button.target=self; button.action = #selector(inkTool(_:)) }
        toolbar.inspect.target = self; toolbar.inspect.action = #selector(readText)
        toolbar.pin.target = self; toolbar.pin.action = #selector(pinCrop)
        toolbar.scroll.target = self; toolbar.scroll.action = #selector(stageScroll)
        toolbar.inkMore.target=self;toolbar.inkMore.action = #selector(inkMenu(_:))
        for (parent,tools) in [(SelectionInk.Tool.arrow,[SelectionInk.Tool.arrow,.line]),(.box,[.box,.ellipse])] {
            let menu=NSMenu()
            menu.delegate=self
            for tool in tools {
                let item=NSMenuItem(title:tool.label+"　"+tool.shortcut.uppercased(),action:#selector(inkCommand(_:)),keyEquivalent:"")
                item.target=self;item.tag=100+tool.rawValue;menu.addItem(item)
            }
            toolbar.inkButtons[parent.rawValue].menu=menu
        }
        toolbar.redoInk.target=self; toolbar.redoInk.action = #selector(redoInkAction)
        toolbar.undoInk.target=self;toolbar.undoInk.action = #selector(undoInkAction)
        toolbar.confirm.target = self; toolbar.confirm.action = #selector(confirmSelection)
        toolbar.redraw.target = self; toolbar.redraw.action = #selector(redrawSelection)
        toolbar.cancel.target = self; toolbar.cancel.action = #selector(cancelSelection)
        toolbar.customize.target = self; toolbar.customize.action = #selector(toggleStyleInspector)
        toolbar.inspector.onChange = { [weak self] appearance in
            guard let self else { return }; self.setAppearance(appearance); self.onAppearanceChange?(appearance)
        }
        toolbar.inspector.onReset = { [weak self] in
            guard let self, let initial = self.initialAppearance else { return }
            self.setAppearance(initial); self.onAppearanceChange?(initial)
        }
        toolbar.inspector.onClose = { [weak self] in self?.closeStyleInspector(discardInvalidInput: true) }
        toolbar.inspector.frameStyle.menu?.delegate = self
        toolbar.inspector.ratio.menu?.delegate = self
        addSubview(toolbar)
        return toolbar
    }()
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configureStyles(presets: [StylePreset], appearance: SelectionAppearance?, confirmTitle: String) {
        self.presets = presets; self.outputAppearance = appearance; initialAppearance = appearance
        guard adjustable || inkEnabled else { return }
        toolbar.confirm.title = confirmTitle + " ↩"
        let menu = NSMenu(title: "本次截图样式"); menu.delegate = self
        let title = NSMenuItem(title: stagePreset == nil ? "本次截图样式 · 不改变默认" : "选中预设后，下次截图沿用", action: nil, keyEquivalent: ""); title.isEnabled = false; menu.addItem(title)
        let plain = styleItem("普通截图（不美化）", tag: -1)
        plain.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil); menu.addItem(plain)
        let custom = styleItem("自定义样式…", tag: -2)
        custom.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil); menu.addItem(custom)
        // Draw tiny swatches instead of synchronously compositing up to 100 full styled images.
        for builtIn in [true, false] {
            let entries = presets.enumerated().filter { $0.element.isBuiltIn == builtIn }
            guard !entries.isEmpty else { continue }
            menu.addItem(.separator())
            let heading = NSMenuItem(title: builtIn ? "内置预设" : "我的预设", action: nil, keyEquivalent: ""); heading.isEnabled = false; menu.addItem(heading)
            for (index, preset) in entries {
                let item = styleItem(preset.name, tag: index)
                item.image = SelectionToolbar.swatch(preset.style)
                menu.addItem(item)
            }
        }
        if stagePreset != nil {
            let once = NSMenuItem(title: "仅本次应用", action: nil, keyEquivalent: "")
            let entries = NSMenu()
            for (index, preset) in presets.enumerated() {
                let item = styleItem(preset.name, tag: index)
                item.image = SelectionToolbar.swatch(preset.style)
                entries.addItem(item)
            }
            once.submenu = entries
            menu.insertItem(once, at: 3)
        }
        toolbar.styles.menu = menu
        if recordingSelection { toolbar.styles.isHidden = true; toolbar.customize.isHidden = true; toolbar.recordingNote.isHidden = false }
        refresh()
    }
    private func styleItem(_ title: String, tag: Int) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selectAppearance(_:)), keyEquivalent: "")
        item.tag = tag; item.target = self; return item
    }
    @objc private func selectAppearance(_ sender: NSMenuItem) {
        if sender.tag == -2 { openStyleInspector(); return }
        guard var next = outputAppearance ?? initialAppearance else { return }
        if sender.tag == -1 { next.enabled = false; next.choice = nil }
        else if presets.indices.contains(sender.tag) {
            let preset = presets[sender.tag]
            next = SelectionAppearance(style: preset.style, enabled: true, name: preset.name, presetID: preset.id,
                                       choice: sender.menu === toolbar.styles.menu ? stagePreset?(preset.id) : nil)
        } else { return }
        setAppearance(next); onAppearanceChange?(next); window?.makeFirstResponder(self)
    }
    func setAppearance(_ appearance: SelectionAppearance) {
        guard appearance.style.isValid else { return }
        self.outputAppearance = appearance; toolbar.inspector.apply(appearance); refresh()
    }
    @objc private func toggleStyleInspector() {
        if styleInspectorOpen { closeStyleInspector() } else { openStyleInspector() }
    }
    private func openStyleInspector() {
        closeInkPanel()
        guard ready else { return }
        styleInspectorOpen = true
        toolbar.inspector.apply(outputAppearance ?? SelectionAppearance(style: CaptureStyle(), enabled: false, name: "自定义"))
        refresh(); window?.makeFirstResponder(self)
    }
    private func closeStyleInspector(discardInvalidInput: Bool = false) {
        guard styleInspectorOpen else { return }
        if !discardInvalidInput && !toolbar.inspector.commitColors(notify: true) { NSSound.beep(); return }
        if let outputAppearance { toolbar.inspector.apply(outputAppearance) }
        styleInspectorOpen = false; stopStylePreview(); refresh(); window?.makeFirstResponder(self)
    }
    func stopStylePreview() { previewTask?.cancel(); previewTask = nil; previewRequest = nil; previewRevision += 1 }
    private func requestStylePreview() {
        guard styleInspectorOpen, ready, let appearance = outputAppearance else { return }
        let request = PreviewRequest(rectangle: rectangle, appearance: appearance, marks: ink.marks)
        guard request != previewRequest else { return }
        stopStylePreview(); previewRequest = request
        let revision = previewRevision, frame = frozenFrame
        toolbar.inspector.showPreviewStatus(frame == nil ? "此模式无冻结预览，确认后按原图输出" : "正在更新…")
        guard let frame else { return }
        previewTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 65_000_000)
                let worker = Task.detached(priority: .userInitiated) {
                    let crop = try frame.cropped(to: request.rectangle)
                    try Task.checkCancellation()
                    let image = try EditedImageRenderer.render(crop, edits:frame.edits(for:request.rectangle,marks:request.marks))
                    return try StyleCompositor.render(image, style: appearance.enabled ? appearance.style : nil, previewLimit: 820)
                }
                let image = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
                guard !Task.isCancelled, let self, self.styleInspectorOpen, self.previewRevision == revision else { return }
                self.toolbar.inspector.showPreview(image)
            } catch {
                guard !Task.isCancelled, let self, self.previewRevision == revision else { return }
                self.toolbar.inspector.showPreviewStatus("预览失败：" + error.localizedDescription)
            }
        }
    }
    func menuWillOpen(_ menu: NSMenu) { closeInkPanel(); onMenuTracking?(true) }
    func menuDidClose(_ menu: NSMenu) {
        onMenuTracking?(false)
        // Choosing a native popup item may otherwise leave the popup as the key
        // responder, swallowing Return/arrow keys intended for the selection.
        if styleInspectorOpen, let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor { return }
        window?.makeFirstResponder(self)
    }
    var inkState: SelectionInk.Snapshot {
        .init(rectangle: rectangle, marks: ink.marks, windowID: selectedWindow?.id,
              windowMode: windowMode, selection: ink.selection)
    }
    private func applyInkState(_ s:SelectionInk.Snapshot) {
        hoveredWindow = nil
        rectangle=s.rectangle;ready = !rectangle.isEmpty;windowMode=s.windowMode;selectedWindow=s.windowID.flatMap { id in windows.first { $0.id==id } }
        ink.marks = s.marks
        ink.selection = ink.tool.editsEdges ? s.selection : []
        ink.stroke = nil; gesture = nil; refresh()
    }
    func recordInkStep() {
        defer { ink.before=nil }
        guard task != .scroll, let before=ink.before, !before.matchesContent(inkState) else { return }
        ink.past.append(before);if ink.past.count>80 { ink.past.removeFirst() };ink.future=[]
    }
    @objc private func redoInkAction(){ travelInk(redo:true) }
    @objc private func undoInkAction(){ travelInk(redo:false) }
    func travelInk(redo:Bool) {
        guard draft == nil, ink.stroke == nil, gesture == nil else { return }
        if redo { guard let s=ink.future.popLast() else { return };ink.past.append(inkState);applyInkState(s) }
        else { guard let s=ink.past.popLast() else { return };ink.future.append(inkState);applyInkState(s) }
        window?.makeFirstResponder(self)
    }
    func resetToolbarPosition() { manualToolbar = nil; refresh() }
    func moveToolbar(to point: CGPoint, remember: Bool = true) {
        let size = toolbar.frame.size
        let x = max(8, min(bounds.maxX-size.width-8, point.x.rounded()))
        var y = max(8, min(bounds.maxY-size.height-8, point.y.rounded()))
        if ink.tool == .move && !styleInspectorOpen {
            // Don't strand a resize handle under a dragged toolbar.
            let handles = SelectionHandle.allCases.map { $0.point(in: rectangle) }
            func clear(_ top: CGFloat) -> Bool {
                let box = CGRect(x: x,y: top,width:size.width,height:size.height).insetBy(dx:-8,dy:-8)
                return top >= 8 && top+size.height <= bounds.maxY-8 && !handles.contains { box.contains($0) }
            }
            if !clear(y) {
                let rows = handles.flatMap { [$0.y+10,$0.y-size.height-10] }.filter(clear)
                if let best = rows.min(by: { abs($0-y) < abs($1-y) }) { y = best }
            }
        }
        toolbar.setFrameOrigin(CGPoint(x: x, y: y))
        if remember { manualToolbar = toolbar.frame.origin; layoutInkControls(); updatePixelBadge() }
    }
    func resetSelection() {
        manualToolbar = nil; hideLens(); sizePanel?.dismiss()
        draft?.removeFromSuperview();draft=nil;outputError=nil
        scrollOrigin = nil
        ink.marks=[];ink.selected=nil;ink.stroke=nil;ink.before=nil;ink.past=[];ink.future=[];ink.pendingReselect=nil;ink.tool = .move
        styleInspectorOpen = false; stopStylePreview()
        gesture = nil; rectangle = .zero; ready = false; selectedWindow = nil; hoveredWindow = nil; refresh()
    }
    @objc func redrawSelection() {
        manualToolbar = nil; hideLens(); sizePanel?.dismiss()
        if ready && inkEnabled {
            ink.pendingReselect=inkState;ink.tool = .move;ink.selected=nil;ink.marks=[];ready=false;rectangle = .zero;selectedWindow=nil
            styleInspectorOpen=false;stopStylePreview();refresh()
        } else { resetSelection() }
        refreshWindowPreview()
        window?.makeFirstResponder(self)
    }
    @objc func cancelSelection() { onFinish?(nil) }
    @objc func confirmSelection() {
        if let sizePanel { sizePanel.submit(); return }
        hideLens()
        guard cancelRecognition == nil, ready, gesture == nil, ink.stroke == nil else { return }
        if draft != nil { finishText();return }
        if inkEnabled, frozenFrame?.partialText(in:rectangle,marks:ink.marks) == true {
            outputError="文字被裁切，请移入选区或扩大范围";needsDisplay=true;return
        }
        if inkEnabled && !inkPanel.isHidden {
            guard inkPanel.commitInput() else { return }
            closeInkPanel()
        }
        guard !styleInspectorOpen || toolbar.inspector.commitColors(notify: true) else { NSSound.beep(); return }
        if task == .scroll {
            guard ink.marks.isEmpty else { return }
            guard SelectionGeometry.pixelSize(for: rectangle, backingScale: frozenFrame?.scale ?? scale).height >= 120 else {
                outputError = "拼接需要至少 120 px 高，请拉高选区"; needsDisplay = true; return
            }
            intent = .scroll
            defer { intent = .copy }
            if let selectedWindow { onWindow?(selectedWindow) } else { onFinish?(rectangle) }
        } else if let selectedWindow { onWindow?(selectedWindow) }
        else if rectangle.width >= 3 && rectangle.height >= 3 { onFinish?(rectangle) }
    }
    private lazy var pixelBadge: CapturePanelButton = {
        let badge = CapturePanelButton(caption: "", target: self, action: #selector(editSize))
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        badge.toolTip = "精确尺寸、比例与贴合内容 · ⌥ 方向键移动 1 px"
        badge.setAccessibilityLabel("调整截图像素尺寸")
        badge.isHidden = true
        addSubview(badge, positioned: .below, relativeTo: toolbar)
        return badge
    }()
    fileprivate func hideBadge() { pixelBadge.isHidden = true }
    private func updatePixelBadge() {
        guard inkEnabled, ready, task == .image, !toolbar.isHidden, sizePanel == nil,
              cancelRecognition == nil, draft == nil, !styleInspectorOpen else { pixelBadge.isHidden = true; return }
        let label = toolbar.info.stringValue + " ▾"
        pixelBadge.title = label
        let width = ceil((label as NSString).size(withAttributes:[.font:pixelBadge.font!]).width)+22
        let x = min(max(6, rectangle.minX), bounds.width-width-6)
        let above = CGRect(x:x, y:rectangle.minY-33, width:width, height:24)
        let below = CGRect(x:x, y:rectangle.maxY+9, width:width, height:24)
        let panels = [toolbar,quickBar,inkPanel].filter { !$0.isHidden }.map(\.frame)
        guard let box = [above,below].first(where: { b in
            bounds.contains(b) && !panels.contains { $0.intersects(b) }
        }) else { pixelBadge.isHidden = true; return }
        pixelBadge.frame = box
        pixelBadge.isHidden = false
    }
    @objc func editSize() {
        guard ready, inkEnabled, let frozenFrame, task == .image, draft == nil, sizePanel == nil,
              cancelRecognition == nil, gesture == nil else { return }
        if !inkPanel.isHidden { guard inkPanel.commitInput() else { return }; closeInkPanel() }
        if styleInspectorOpen { closeStyleInspector(); guard !styleInspectorOpen else { return } }
        hideLens()
        let panel = PixelSizePanel(frozenFrame, selection:rectangle, fixed: fixedSize != nil, marked: !ink.marks.isEmpty)
        panel.onDone = { [weak self] rect,size in
            guard let self else { return }
            self.sizePanel?.stopFit()
            self.sizePanel?.removeFromSuperview(); self.sizePanel = nil
            if let rect {
                self.ink.before = self.inkState
                self.convertWindowToArea()
                self.rectangle = rect
                if self.fixedSize != size {
                    self.fixedSize = size
                    self.onFixedSize?(size)
                }
                self.recordInkStep()
            }
            self.refresh()
            self.window?.makeFirstResponder(self)
        }
        let x = min(max(8, rectangle.minX), bounds.width-panel.frame.width-8)
        let y = min(max(8, rectangle.minY), bounds.height-panel.frame.height-8)
        panel.setFrameOrigin(CGPoint(x:x,y:y))
        sizePanel = panel
        needsDisplay = true
        addSubview(panel)
        toolbar.isHidden = true; pixelBadge.isHidden = true; hideInkControls()
        window?.defaultButtonCell = panel.apply.cell as? NSButtonCell
        window?.makeFirstResponder(panel.w)
        panel.w.selectText(nil)
    }
    private func updateCreation(_ value: SelectionCreation, to point: CGPoint, flags: NSEvent.ModifierFlags) {
        var drag = value
        drag.advance(to: point, in: bounds, square: flags.contains(.shift), frame: frozenFrame,
                     fixedSize: inkEnabled && task == .image ? fixedSize : nil)
        rectangle = drag.rectangle
        gesture = .create(drag)
        if drag.panning { NSCursor.closedHand.set() }
    }
    func interruptPan() {
        guard case .create(let drag) = gesture, drag.panning else { return }
        gesture = nil; rectangle = .zero
        if let saved = ink.pendingReselect {
            ink.pendingReselect = nil; ink.before = nil; applyInkState(saved)
        } else { refresh() }
        NSCursor.crosshair.set()
    }
    private func moveLens(_ point: CGPoint) {
        guard inkEnabled, let frozenFrame, task == .image, draft == nil, ink.stroke == nil, sizePanel == nil, cancelRecognition == nil else { hideLens(); return }
        if lens.superview == nil { addSubview(lens) }
        lens.show(at: point, source: frozenFrame, in: self)
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49, case .create(var drag) = gesture, drag.panning {
            drag.endPan(); gesture = .create(drag)
            NSCursor.crosshair.set(); needsDisplay = true
            return
        }
        if event.keyCode == 6 && lens.superview != nil { hideLens(); return }
        super.keyUp(with: event)
    }
    func hideLens() { lens.isHidden = true; lens.removeFromSuperview() }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if ready && (!inkEnabled || ink.tool == .move) {
            addCursorRect(rectangle, cursor: .openHand)
            for y in [rectangle.minY, rectangle.maxY] {
                addCursorRect(CGRect(x: rectangle.minX, y: y - 5, width: rectangle.width, height: 10).intersection(bounds), cursor: .resizeUpDown)
            }
            for x in [rectangle.minX, rectangle.maxX] {
                addCursorRect(CGRect(x: x - 5, y: rectangle.minY, width: 10, height: rectangle.height).intersection(bounds), cursor: .resizeLeftRight)
            }
            for handle in SelectionHandle.allCases {
                let point = handle.point(in: rectangle)
                let cursor: NSCursor = [.top, .bottom].contains(handle) ? .resizeUpDown : ([.left, .right].contains(handle) ? .resizeLeftRight : .crosshair)
                addCursorRect(CGRect(x: point.x - 7, y: point.y - 7, width: 14, height: 14).intersection(bounds), cursor: cursor)
            }
        }
    }
    private func handle(at point: CGPoint) -> SelectionHandle? {
        if let handle = SelectionHandle.allCases.first(where: { handle in
            let anchor = handle.point(in: rectangle)
            return abs(point.x - anchor.x) <= 7 && abs(point.y - anchor.y) <= 7
        }) { return handle }
        if point.x >= rectangle.minX && point.x <= rectangle.maxX {
            if abs(point.y - rectangle.minY) <= 5 { return .top }
            if abs(point.y - rectangle.maxY) <= 5 { return .bottom }
        }
        if point.y >= rectangle.minY && point.y <= rectangle.maxY {
            if abs(point.x - rectangle.minX) <= 5 { return .left }
            if abs(point.x - rectangle.maxX) <= 5 { return .right }
        }
        return nil
    }
    override func mouseDown(with event: NSEvent) {
        if let sizePanel { sizePanel.dismiss(); return }
        guard cancelRecognition == nil else {return}
        if draft != nil { finishText();return }
        if inkEnabled && !ready && canPreview?() == false { return }
        outputError=nil
        if inkEnabled && !inkPanel.isHidden {
            guard inkPanel.commitInput() else { return }
            closeInkPanel()
        }
        if styleInspectorOpen {
            closeStyleInspector()
            guard !styleInspectorOpen else { return }
        }
        window?.makeKey(); window?.makeFirstResponder(self); onActivate?()
        let point = convert(event.locationInWindow, from: nil)
        let cropHandle = ready && (!inkEnabled || ink.tool == .move) ? handle(at: point) : nil
        if inkEnabled {
            ink.before = ink.pendingReselect ?? (ready ? inkState : nil)
            let hit = inkHit(point, cropHandle: cropHandle != nil)
            if beginInk(point, hit: hit, flags: event.modifierFlags) { pixelBadge.isHidden = true; hideLens(); hideInkControls(); return }
            if ready && (ink.tool != .move || (!rectangle.contains(point) && cropHandle == nil)) {
                ink.before = nil
                return
            }
        }
        if let cropHandle { gesture = .resize(rectangle, point, cropHandle) }
        else if ready, rectangle.contains(point) { gesture = .move(rectangle, point) }
        else if inkEnabled {
            // Capture the press target, not the release target. A tiny hand
            // movement across a popover edge must not select the parent window.
            updateHoverAt(point)
            taskBar.isHidden = true
            gesture = .pending(point, hoveredWindow)
            return
        }
        else if windowMode { updateHoverAt(point); return }
        else { selectedWindow = nil; ready = false; rectangle = .zero; gesture = .create(SelectionCreation(start: point)) }
        if inkEnabled { taskBar.isHidden = true }
        if inkEnabled { pixelBadge.isHidden = true }; hideInkControls(); toolbar.isHidden = true; needsDisplay = true; publishGeometry(dragging: true)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if lens.superview != nil { moveLens(point) }
        if ink.stroke != nil { dragInk(point,shift:event.modifierFlags.contains(.shift));return }
        guard let gesture else { return }
        switch gesture {
        case .pending(let start, _):
            guard CaptureWindow.beginsDrag(from: start, to: point) else { return }
            hoveredWindow = nil
            windowMode = false
            updateCreation(SelectionCreation(start: start), to: point, flags: event.modifierFlags)
            publishGeometry(dragging: true)
        case .create(let drag): updateCreation(drag, to: point, flags: event.modifierFlags)
        case .move(let original, let anchor):
            if inkEnabled && hypot(point.x-anchor.x,point.y-anchor.y)<3 { return }
            if inkEnabled { ink.selected=nil }
            rectangle = SelectionGeometry.moved(original, by: CGSize(width: point.x - anchor.x, height: point.y - anchor.y), in: bounds)
            if inkEnabled, let frozenFrame {
                let pixels = SelectionGeometry.pixelSize(for: original, backingScale: frozenFrame.scale)
                rectangle = CapturePixelSize(Int(pixels.width),Int(pixels.height)).rectangle(at: rectangle.origin, in: frozenFrame) ?? rectangle
            }
            if rectangle != original { convertWindowToArea() }; NSCursor.closedHand.set()
        case .resize(let original, let anchor, let handle):
            rectangle = SelectionGeometry.resized(original, handle: handle, by: CGSize(width: point.x - anchor.x, height: point.y - anchor.y), in: bounds)
            if rectangle != original { convertWindowToArea() }
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        defer { publishGeometry() }
        if ink.stroke != nil {
            mouseDragged(with:event); endInk(); recordInkStep(); refresh()
            mouseMoved(with:event)
            return
        }
        if gesture != nil {
            if case .move(_,let a)=gesture, inkEnabled {
                let p=convert(event.locationInWindow,from:nil)
                if hypot(p.x-a.x,p.y-a.y)<3 { ink.selected = nil }
            }
            mouseDragged(with: event)
            if case .pending(_, let target) = gesture {
                gesture = nil
                guard let target else {
                    refresh()
                    updateHoverAt(convert(event.locationInWindow, from: nil))
                    return
                }
                lockWindow(target)
                return
            }
            if case .create(let drag) = gesture, drag.panning { NSCursor.crosshair.set() }
            gesture = nil
            let valid = rectangle.width >= 3 && rectangle.height >= 3
            if inkEnabled && !valid {
                rectangle = .zero
                updateHoverAt(convert(event.locationInWindow, from: nil))
                refresh()
                return
            }
            let editOnce = inkEnabled && (ready || ink.pendingReselect != nil || event.modifierFlags.contains(.option))
            if adjustable || editOnce || task != .image {
                let initial = !ready
                ready = valid
                if !valid { rectangle = .zero }
                else if inkEnabled { recordInkStep(); ink.pendingReselect = nil }
                if initial && valid { completeRange() } else { refresh() }
            }
            else if recordingSelection && externalRecordingControls && !valid { resetSelection() }
            else { onFinish?(valid ? rectangle : nil) }
        } else if windowMode, !inkEnabled, !ready, let hoveredWindow {
            if adjustable {
                selectedWindow = hoveredWindow; rectangle = hoveredWindow.frame.intersection(bounds)
                ready = !rectangle.isNull && !rectangle.isEmpty; if inkEnabled {recordInkStep();ink.pendingReselect=nil}; refresh()
            } else { onWindow?(hoveredWindow) }
        }
    }
    private func lockWindow(_ target: CaptureWindow) {
        selectedWindow = target
        rectangle = target.frame
        hoveredWindow = nil
        ready = true
        ink.before = ink.pendingReselect
        recordInkStep()
        ink.pendingReselect = nil
        completeRange()
    }
    private func convertWindowToArea() { if selectedWindow != nil { selectedWindow = nil; windowMode = false } }
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if let reader {
            if reader.editor.hasMarkedText() { return super.performKeyEquivalent(with: event) }
            if event.keyCode == 53 { reader.dismiss(); return true }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 48, (modifiers.isEmpty || modifiers == .shift), reader.step(modifiers.isEmpty ? 1 : -1) { return true }
            if event.keyCode == 36, modifiers == .option, reader.mask.isEnabled { reader.redact(); return true }
            if modifiers == .command, event.charactersIgnoringModifiers == "c" { reader.copyResult(); return true }
            if !(window?.firstResponder is NSTextView) { return super.performKeyEquivalent(with: event) }
        } else if cancelRecognition != nil { if event.keyCode == 53 { cancelRecognition?() }; return true }
        if task == .scroll && ready { return super.performKeyEquivalent(with: event) }
        if let editor=window?.firstResponder as? NSTextView {
            let flags=event.modifierFlags.intersection([.command,.shift,.control,.option])
            switch (flags,event.charactersIgnoringModifiers?.lowercased()) {
            case (.command,"c"): editor.copy(nil);return true
            case (.command,"v"): editor.paste(nil);return true
            case (.command,"x"): editor.cut(nil);return true
            case (.command,"a"): editor.selectAll(nil);return true
            case (.command,"z"): editor.undoManager?.undo();return true
            case ([.command,.shift],"z"): editor.undoManager?.redo();return true
            default:return super.performKeyEquivalent(with:event)
            }
        }
        if sizePanel != nil { return super.performKeyEquivalent(with:event) }
        if inkEnabled && ready && !styleInspectorOpen && inkPanel.isHidden && gesture == nil && ink.stroke == nil && !event.isARepeat {
            let flags=event.modifierFlags.intersection([.shift,.command,.control,.option])
            switch (flags,event.charactersIgnoringModifiers?.lowercased()) {
            case (.command,"p"): pinCrop(); return true
            case (.command,"d") where !ink.selection.isEmpty: duplicateInk(); return true
            case (.command,"s"): performIntent(.save);return true
            case (.command,"c"): performIntent(.copy);return true
            case ([.command,.shift],"c"): performIntent(.recognize);return true
            default: break
            }
        }
        if inkEnabled, window?.firstResponder === inkPanel.chip, !inkPanel.chip.isHidden, [36,76].contains(event.keyCode) { toggleInkPanel(); return true }
        if inkEnabled && ready && !styleInspectorOpen && event.keyCode==6 && event.modifierFlags.contains(.command) {
            travelInk(redo:event.modifierFlags.contains(.shift));return true
        }
        return super.performKeyEquivalent(with:event)
    }
    override func rightMouseDown(with event: NSEvent) { cancelOperation(nil) }
    override func cancelOperation(_ sender: Any?) {
        if let sizePanel { sizePanel.dismiss(); return }
        if lens.superview != nil { hideLens(); return }
        if let cancelRecognition { cancelRecognition();return }
        if task != .image {
            if !ready, let onTask { onTask(.image) } else { backToImage() }
            return
        }
        if case .create = gesture, inkEnabled {
            gesture = nil; NSCursor.crosshair.set()
        }
        if draft != nil { finishText(save:false) }
        else if inkEnabled && !inkPanel.isHidden { closeInkPanel(focus:true) }
        else if styleInspectorOpen { closeStyleInspector(discardInvalidInput: true) }
        else if inkEnabled, let s=ink.pendingReselect {ink.pendingReselect=nil;ink.before=nil;applyInkState(s)}
        else if inkEnabled,(ink.stroke != nil || gesture != nil),let s=ink.before { ink.before=nil;applyInkState(s) }
        else if inkEnabled, !ink.selection.isEmpty { ink.selected=nil;refresh() } else { cancelSelection() }
    }
    override func keyDown(with event: NSEvent) {
        if let sizePanel {
            if event.keyCode == 53 { sizePanel.dismiss() }
            else if [36,76].contains(event.keyCode) { sizePanel.submit() }
            else { super.keyDown(with:event) }
            return
        }
        if inkEnabled && draft == nil && cancelRecognition == nil && !styleInspectorOpen && inkPanel.isHidden
            && event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty {
            if event.keyCode == 6 {
                if let p = window?.mouseLocationOutsideOfEventStream { moveLens(convert(p,from:nil)) }
                return
            }
            if event.keyCode == 8 && lens.superview != nil && !lens.isHidden {
                moveLens(lens.point)
                if !event.isARepeat, lens.superview != nil, !lens.isHidden, let hex = lens.hex {
                    colorBoard.clearContents()
                    outputError = colorBoard.setString(hex,forType:.string) ? "已复制色值 " + hex : "色值复制失败"
                    needsDisplay = true
                }
                return
            }
        }
        if let cancelRecognition { if event.keyCode == 53 { cancelRecognition() }; return }
        if inkEnabled && !inkPanel.isHidden {
            if event.keyCode == 53 { closeInkPanel(focus:true) }
            else if event.keyCode == 6 && event.modifierFlags.contains(.command) { travelInk(redo:event.modifierFlags.contains(.shift)) }
            else if ![36,76].contains(event.keyCode) { super.keyDown(with:event) }
            return
        }
        if styleInspectorOpen {
            if event.keyCode == 53 { closeStyleInspector(discardInvalidInput: true) }
            else if event.keyCode == 36 || event.keyCode == 76 { closeStyleInspector() }
            else { super.keyDown(with: event) }
            return
        }
        if event.keyCode == 49, inkEnabled, task == .image, draft == nil, !event.isARepeat,
           event.modifierFlags.intersection([.command, .control]).isEmpty, case .create(var drag) = gesture {
            drag.beginPan(); gesture = .create(drag)
            if drag.panning { hideLens(); NSCursor.closedHand.set(); needsDisplay = true }
            return
        }
        if event.keyCode == 53 { cancelOperation(nil) }
        else if gesture != nil || ink.stroke != nil || draft != nil { return }
        else if inkEnabled && !ready && !event.isARepeat && event.modifierFlags.intersection([.option,.command,.control,.shift]).isEmpty,
                let key = event.charactersIgnoringModifiers, let digit = Int(key), (1...4).contains(digit) {
            chooseTask(taskBar.buttons[digit-1])
        }
        else if inkEnabled && !ready && event.keyCode == 48 { taskBarHidden.toggle(); refresh() }
        else if task == .scroll && ready && !(123...126).contains(event.keyCode) {
            if [36,76].contains(event.keyCode) && !event.isARepeat { confirmSelection() }
        }
        else if inkEnabled && ready && !event.isARepeat &&
            event.modifierFlags.intersection([.option,.command,.control,.shift]).isEmpty,
            let letter=event.charactersIgnoringModifiers?.lowercased(),
            let tool=SelectionInk.Tool.allCases.first(where: { $0.shortcut == letter || ($0 == .mask && letter == "b") }) {
            if tool == .mask { ink.mask = letter == "b" ? .redact : .pixelate }
            if tool == .text { ink.textKind = .text }
            if tool == .highlight { ink.emphasis = .highlight }
            selectTool(tool)
        }
        else if inkEnabled && ready && event.modifierFlags.contains(.command) && event.keyCode==6 { travelInk(redo:event.modifierFlags.contains(.shift)) }
        else if inkEnabled && !ink.selection.isEmpty && [51,117].contains(event.keyCode) { deleteInk() }
        else if event.keyCode == 36 || event.keyCode == 76 {
            guard !event.isARepeat else { return }
            if previewing, let hoveredWindow { onActivate?(); lockWindow(hoveredWindow) }
            else { confirmSelection() }
        }
        else if event.keyCode == 49 && inkEnabled {
            guard !event.isARepeat else { return }
            let enabled = ready || !previewEnabled
            if ready { redrawSelection() }
            if let onTogglePreview { onTogglePreview(enabled) } else { setWindowPreview(enabled) }
        }
        else if event.keyCode == 49 && !windows.isEmpty {
            windowMode.toggle(); resetSelection(); onToggleWindowMode?(windowMode)
            updateHoverAt(convert(window?.convertPoint(fromScreen: NSEvent.mouseLocation) ?? .zero, from: nil))
        } else if ready, (123...126).contains(event.keyCode), event.modifierFlags.intersection([.command, .control]).isEmpty,
                  inkEnabled || !event.modifierFlags.contains(.option) {
            let step = (event.modifierFlags.contains(.shift) ? 10.0 : 1.0) /
                (event.modifierFlags.contains(.option) ? (frozenFrame?.scale ?? scale) : 1)
            let delta = CGSize(width: event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0),
                               height: event.keyCode == 126 ? -step : (event.keyCode == 125 ? step : 0))
            if inkEnabled { ink.before=inkState };convertWindowToArea(); rectangle = SelectionGeometry.moved(rectangle, by: delta, in: bounds);recordInkStep(); refresh()
        } else { super.keyDown(with: event) }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking); self.hoverTracking = nil }
        guard inkEnabled else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTracking = area
    }
    override func mouseEntered(with event: NSEvent) {
        guard event.trackingArea === hoverTracking else { return }
        // Route preview keys to the screen under the cursor, without stealing an active crop or text editor.
        if inkEnabled, !ready, gesture == nil, NSEvent.pressedMouseButtons == 0,
           canPreview?() == true, let window, !window.isKeyWindow {
            window.makeKey()
            window.makeFirstResponder(self)
        }
        mouseMoved(with: event)
    }
    override func mouseExited(with event: NSEvent) {
        hideLens()
        if event.trackingArea === hoverTracking, ink.hover != nil {
            ink.hover = nil
            needsDisplay = true
        }
        if event.trackingArea === hoverTracking && gesture == nil && hoveredWindow != nil {
            hoveredWindow = nil
            needsDisplay = true
        }
    }
    override func mouseMoved(with event: NSEvent) {
        if lens.superview != nil { moveLens(convert(event.locationInWindow, from:nil)) }
        guard gesture == nil, ink.stroke == nil, cancelRecognition == nil, inkEnabled || windowMode else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard ready else { updateHoverAt(p); return }
        guard inkEnabled, task == .image, draft == nil else { return }
        let inPanel = subviews.contains { !$0.isHidden && $0.frame.contains(p) }
        let cropHandle = ink.tool == .move && handle(at: p) != nil
        let hit = inPanel ? nil : inkHit(p, cropHandle: cropHandle)
        if hit != ink.hover {
            ink.hover = hit
            needsDisplay = true
        }
        guard !inPanel, !cropHandle || hit != nil else { return }
        if let hit { (hit.handle == nil ? NSCursor.openHand : .crosshair).set() }
        else { (ink.tool == .move && rectangle.contains(p) ? NSCursor.openHand : .crosshair).set() }
    }
    fileprivate func setWindowPreview(_ enabled: Bool) {
        previewEnabled = enabled
        refreshWindowPreview()
        needsDisplay = true
    }
    func refreshWindowPreview() {
        guard inkEnabled, !ready, gesture == nil, let window else { return }
        updateHoverAt(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }
    private func updateHoverAt(_ point: CGPoint) {
        let allowed = !inkEnabled || (previewEnabled && (canPreview?() ?? true))
        let next = allowed && bounds.contains(point) ? CaptureWindow.hit(point, in: windows) : nil
        let wasNearTop = hoverPoint.y < bounds.midY
        hoverPoint = point
        // No frame recapture, UI layout or redraw while staying on the same
        // window, except to move an inset hint out of the pointer's way.
        let moveHint = wasNearTop != (point.y < bounds.midY) && (next?.frame.height ?? 0) > bounds.height - 100
        if next?.id != hoveredWindow?.id || moveHint {
            hoveredWindow = next
            needsDisplay = true
        }
    }
    func refresh() {
        if lens.superview != nil { hideLens() }
        defer { if inkEnabled { updatePixelBadge() } }
        ink.hover = nil
        needsDisplay = true; window?.invalidateCursorRects(for: self)
        if cancelRecognition != nil {
            toolbar.isHidden = true; taskBar.isHidden = true; hideInkControls()
            window?.defaultButtonCell = nil
            return
        }
        if inkEnabled {
            if gesture != nil || (!ready && (taskBarHidden || ink.pendingReselect != nil)) || (ready && task != .scroll) {
                taskBar.isHidden = true
            } else {
                taskBar.show(task, in: bounds, selection: ready ? rectangle : nil)
            }
            if ready && task == .scroll {
                toolbar.isHidden = true
                hideInkControls()
                window?.defaultButtonCell = taskBar.start.cell as? NSButtonCell
                return
            }
        }
        toolbar.isHidden = !ready || externalRecordingControls || draft != nil
        window?.defaultButtonCell = draft == nil && ready && !styleInspectorOpen && !externalRecordingControls && (!inkEnabled || inkPanel.isHidden) ? toolbar.confirm.cell as? NSButtonCell : nil
        toolbar.inspector.isHidden = !styleInspectorOpen
        toolbar.customize.title = ""
        toolbar.customize.toolTip = styleInspectorOpen ? "完成样式调整" : "自定义本次样式"
        toolbar.customize.state = styleInspectorOpen ? .on : .off
        publishGeometry()
        guard ready else { hideInkControls();return }
        let size = SelectionGeometry.pixelSize(for: selectedWindow?.frame ?? rectangle, backingScale: frozenFrame?.scale ?? scale)
        toolbar.info.stringValue = "\(Int(size.width)) × \(Int(size.height)) px"
        if let appearance = outputAppearance {
            toolbar.styles.title = appearance.enabled ? "样式：\(appearance.name)" : "样式：普通截图"
            let scope = appearance.enabled && appearance.choice != nil ? "，截图完成后沿用所选预设" : ""
            toolbar.styles.toolTip = "本次样式：\(appearance.enabled ? appearance.name : "普通截图")" + scope
            let selected = !appearance.enabled ? -1 : (presets.firstIndex {
                ($0.id == appearance.presetID || (appearance.presetID == nil && $0.name == appearance.name)) && $0.style == appearance.style
            } ?? -2)
            for item in toolbar.styles.menu?.items ?? [] where item.action != nil { item.state = item.tag == selected ? .on : .off }
        }
        toolbar.markupMode = inkEnabled
        if inkEnabled {
            toolbar.currentTool = ink.tool
            updateInkControls()
            toolbar.styles.title = outputAppearance.flatMap { $0.enabled ? $0.name : nil } ?? "普通"
            toolbar.styles.summarySwatch = outputAppearance.flatMap { $0.enabled ? SelectionToolbar.swatch($0.style) : nil }
            toolbar.confirm.title="复制 ↵"
        }
        let height:CGFloat = inkEnabled ? 44 : SelectionToolbar.compactHeight
        let width: CGFloat = min(bounds.width - 16, inkEnabled ? 760 : 420)
        let inspectorHeight = styleInspectorOpen ? SelectionStyleInspector.preferredHeight(for: width - 32) + 12 : 0
        toolbar.frame = SelectionGeometry.toolbarFrame(for: rectangle, size: CGSize(width: width, height: height + inspectorHeight), in: bounds)
        if inkEnabled { moveToolbar(to: manualToolbar ?? toolbar.frame.origin, remember:false) }
        toolbar.needsLayout = true
        if allowsMarkup { layoutInkControls() }
        requestStylePreview()
    }
    override func draw(_ dirtyRect: NSRect) {
        if let frozenImage {
            NSGraphicsContext.current?.imageInterpolation = .none
            frozenImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        }
        let visible = rectangle.width > 0 ? rectangle : (hoveredWindow?.frame ?? .zero)
        drawInk(in:visible)
        let shade = NSBezierPath(rect: bounds)
        if !visible.isEmpty { shade.append(NSBezierPath(rect: visible)); shade.windingRule = .evenOdd }
        NSColor.black.withAlphaComponent(0.38).setFill(); shade.fill()
        if previewing {
            drawWindowPreview(visible, pointer: hoverPoint)
            return
        }
        if !visible.isEmpty {
            NSColor.black.withAlphaComponent(0.45).setStroke()
            let outer = NSBezierPath(rect: visible.insetBy(dx: -1, dy: -1)); outer.lineWidth = 2; outer.stroke()
            CaptureTheme.accentNS.setStroke()
            let path = NSBezierPath(rect: visible.insetBy(dx: 0.5, dy: 0.5)); path.lineWidth = 1.5; path.stroke()
            if ready && cancelRecognition == nil && sizePanel == nil && (!inkEnabled || ink.tool == .move) {
                for handle in SelectionHandle.allCases {
                    let point = handle.point(in: visible), rect = CGRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
                    NSColor.white.setFill(); NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
                    CaptureTheme.accentNS.setStroke(); NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).stroke()
                }
            } else if !ready {
                let size = SelectionGeometry.pixelSize(for: visible, backingScale: scale)
                let label = windowMode ? String((hoveredWindow?.title ?? "窗口").prefix(32)) : "\(Int(size.width)) × \(Int(size.height)) px"
                drawPill(label, at: CGPoint(x: min(bounds.width - 250, max(10, visible.midX - 120)), y: min(bounds.height - 45, max(10, visible.maxY + 12))), width: 240)
            }
        }
        // The property editor owns keyboard focus; don't show a conflicting Return/Esc hint behind it.
        if sizePanel != nil || cancelRecognition != nil || (inkEnabled && !inkPanel.isHidden && outputError == nil) { return }
        let hint: String
        if task == .scroll { hint = ready ? "拖动调整范围  ·  上下慢滚或自动下滚  ·  Esc 返回截图" : "框选滚动区域，避开固定顶栏" }
        else if task == .text { hint = "点选窗口或拖动框选  ·  本机提取文字" }
        else if recordingSelection { hint = ready ? "框内拖动移动 · 边角缩放 · ↩ 开始" : (adjustable ? "框选后调整 · 回车开始 · Esc 取消" : "拖动框选 · 松手后录制 · Esc 取消") }
        else if inkEnabled, case .create(let drag) = gesture {
            hint = drag.panning ? "移动选框  ·  松开空格继续调整" : "按住空格移动选框  ·  ⇧ 正方形  ·  Esc 取消"
        }
        else if ready && styleInspectorOpen { hint = "调整本次样式  ·  ↩ 或 Esc 收起" }
        else if draft != nil { hint = "回车完成文字  ·  ⇧↩ 换行  ·  Esc 放弃" }
        else if ready && inkEnabled && !ink.selection.isEmpty { hint = "⇧ 点选多项  ·  ⌥ 拖动创建副本  ·  Esc 取消选中" }
        else if ready && inkEnabled && ink.tool == .arrow { hint = "拖箭身移动  ·  拖端点转向  ·  空白处继续画" }
        else if ready && inkEnabled && [.counter,.text].contains(ink.tool) { hint = "点按添加" + ink.tool.label + "  ·  ⌘Z 撤销  ·  ↩ 复制" }
        else if ready && inkEnabled && ink.tool != .move { hint = "\(ink.tool == .mask ? ink.mask.label : ink.tool.label) · 拖动绘制　⌘Z 撤销　↩ 复制" }
        else if ready { hint = "拖动调整  ·  按住 Z 放大  ·  ↩ 复制  ·  Esc 取消" }
        else if inkEnabled, let fixedSize, let frozenFrame {
            hint = fixedSize.rectangle(at:.zero,in:frozenFrame) == nil
                ? "固定尺寸超出此屏 · 此处为自由框选"
                : "固定 \(fixedSize.width) × \(fixedSize.height) px · 拖动放置 · 点尺寸可修改"
        }
        else if inkEnabled && !windows.isEmpty { hint = previewEnabled ? "移到窗口上点选  ·  拖动自由框选  ·  空格关闭预选" : "拖动自由框选  ·  空格开启窗口预选" }
        else if windowMode && !inkEnabled { hint = "点选窗口   空格切换框选   Esc 取消" }
        else { hint = adjustable ? "拖动框选后调整   Shift 正方形   Esc 取消" : (inkEnabled ? "松手复制　⌥ 松手标记　Shift 正方形" : "拖动框选   Shift 正方形   Esc 取消") }
        let creating: Bool
        if case .create = gesture { creating = inkEnabled && task == .image } else { creating = false }
        if rectangle.isEmpty || ready || creating {
            let width = min(bounds.width - 24, 460)
            let x = (bounds.width-width)/2
            let prefix = !recordingSelection && frozenImage != nil && width >= 410 ? "画面已定格  ·  " : ""
            let text = outputError ?? prefix + hint
            let top: CGFloat = inkEnabled && !ready && !taskBar.isHidden ? 86 : 28
            let candidates = [top, 6, bounds.maxY-42, bounds.maxY-92]
            let y = candidates.first { value in
                let area = CGRect(x:x, y:value, width:width, height:32).insetBy(dx:-4,dy:-4)
                return (outputError != nil || (!ready && !creating) || !area.intersects(visible)) &&
                    !subviews.contains { !$0.isHidden && area.intersects($0.frame) }
            }
            if let y { drawPill(text, at: CGPoint(x:x, y:y), width:width) }
        }
    }
    private func drawPill(_ text: String, at point: CGPoint, width: Double) {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        let pillWidth = min(width, ceil(size.width) + 28)
        let rect = CGRect(x: (point.x + (width - pillWidth) / 2).rounded(), y: point.y.rounded(), width: pillWidth, height: 32)
        CaptureTheme.chromeNS.withAlphaComponent(0.98).setFill(); NSBezierPath(roundedRect: rect, xRadius: 16, yRadius: 16).fill()
        NSColor.separatorColor.setStroke(); NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 16, yRadius: 16).stroke()
        let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect.insetBy(dx: 12, dy: floor((rect.height - size.height) / 2)), withAttributes: [
            .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph
        ])
    }
}

final class SelectionToolbar: NSVisualEffectView {
    static let compactHeight: CGFloat = 80
    static var expandedHeight: CGFloat { compactHeight + SelectionStyleInspector.height + 12 }
    let info = CaptureAlignedLabel(caption: "")
    let hint = CaptureAlignedLabel(caption: "拖动调整 · 方向键微调")
    let recordingNote = CaptureAlignedLabel(caption: "录制实时画面")
    let styles = CapturePopup(frame: .zero, pullsDown: true)
    let customize = CapturePanelButton(caption: "自定义", target: nil, action: nil)
    let inspector = SelectionStyleInspector()
    let inspectorScroll = NSScrollView()
    let redraw = CapturePanelButton(caption: "重选", target: nil, action: nil)
    let cancel = CapturePanelButton(symbol: NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消截图")!, target: nil, action: nil)
    let confirm = CapturePanelButton(caption: "截图并复制 ↩", target: nil, action: nil)
    var currentTool: SelectionInk.Tool = .move
    var markupMode=false
    let inkButtons=SelectionInk.Tool.allCases.map { t in
        let b=CapturePanelButton(symbol:NSImage(systemSymbolName:t.symbol,accessibilityDescription:nil)!,target:nil,action:nil)
        if t == .text {
            b.image=nil;b.imagePosition = .noImage;b.title="T";b.font = .systemFont(ofSize:16,weight:.medium)
        }
        b.tag=t.rawValue;b.quiet=true;b.toolTip=t.label+"  "+t.shortcut.uppercased();b.setAccessibilityLabel(t.label);return b
    }
    private static func inkButton(_ symbol:String,_ label:String)->CapturePanelButton {
        let b=CapturePanelButton(symbol:NSImage(systemSymbolName:symbol,accessibilityDescription:nil)!,target:nil,action:nil)
        b.quiet=true;b.toolTip=label;b.setAccessibilityLabel(label);return b
    }
    let redoInk=inkButton("arrow.uturn.forward","重做（⇧⌘Z）")
    let undoInk=inkButton("arrow.uturn.backward","撤销（⌘Z）")
    let inkMore=inkButton("ellipsis","更多操作")
    let inspect = inkButton("text.viewfinder","提取文字 · 可选取片段")
    let pin = inkButton("pin","置顶选区，不复制（⌘P）")
    let scroll = inkButton("scroll","转为长截图")
    private let dividers = (0..<2).map { _ in NSBox() }
    let grip = SelectionGrip(frame: .zero)
    private let backplate = NSView()
    override var isFlipped: Bool { true }
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 420, height: Self.compactHeight))
        material = .popover; blendingMode = .withinWindow; state = .active
        wantsLayer = true; layer?.cornerRadius = 16; layer?.masksToBounds = true
        layer?.borderWidth = 1
        // A material alone becomes too translucent over text and in Reduce Transparency.
        backplate.wantsLayer = true
        addSubview(backplate); addSubview(grip); grip.isHidden = true
        updateMaterialColors()
        recordingNote.isHidden = true; recordingNote.font = .systemFont(ofSize: 11); recordingNote.textColor = .secondaryLabelColor; addSubview(recordingNote)
        info.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold); info.textColor = .labelColor
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        info.lineBreakMode = .byTruncatingTail
        info.setAccessibilityLabel("选区像素尺寸与操作提示")
        styles.setAccessibilityLabel("本次截图样式"); styles.toolTip = "仅影响这一次截图，包含内置和自定义预设"
        styles.cell?.lineBreakMode = .byTruncatingTail
        customize.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: nil)
        customize.imagePosition = .imageOnly; customize.setAccessibilityLabel("自定义本次截图样式")
        customize.toolTip = "直接调整背景、颜色、留白、圆角、阴影与窗口边框，仅用于本次截图"
        redraw.image = nil; redraw.imagePosition = .noImage
        redraw.toolTip = "重新选择区域，保留本次样式"; redraw.setAccessibilityLabel("重新选择截图范围")
        cancel.title = ""; cancel.toolTip = "取消截图（Esc）"; cancel.setAccessibilityLabel("取消截图")
        confirm.toolTip = "确认范围与本次样式（Return）"
        for control in [styles, customize, redraw, cancel, confirm] {
            control.controlSize = .regular; control.font = .systemFont(ofSize: 12, weight: .medium)
            addSubview(control)
        }
        for button in [customize, redraw, cancel, confirm] { button.isBordered = false }
        confirm.primary = true
        inspectorScroll.drawsBackground = false; inspectorScroll.hasVerticalScroller = true; inspectorScroll.autohidesScrollers = true
        inspectorScroll.documentView = inspector; inspectorScroll.isHidden = true; inspector.isHidden = true; addSubview(inspectorScroll)
        addSubview(info); addSubview(hint)
        for b in inkButtons+[undoInk,redoInk,inkMore,inspect,pin,scroll] { b.isHidden=true;addSubview(b) }
        for divider in dividers { divider.boxType = .separator; divider.isHidden = true; addSubview(divider) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateMaterialColors() }
    private func updateMaterialColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            backplate.layer?.backgroundColor = CaptureTheme.chromeNS.withAlphaComponent(0.98).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) {}
    override func layout() {
        super.layout()
        backplate.frame = bounds
        info.frame = CGRect(x: 16, y: 8, width: 125, height: 30)
        recordingNote.frame = CGRect(x: 145, y: 8, width: bounds.width - 159, height: 30)
        styles.frame = CGRect(x: 145, y: 8, width: bounds.width - 197, height: 30)
        customize.frame = CGRect(x: bounds.width - 46, y: 8, width: 30, height: 30)
        hint.frame = CGRect(x: 16, y: 42, width: max(0, bounds.width - 250), height: 30)
        redraw.frame = CGRect(x: bounds.width - 226, y: 42, width: 67, height: 30)
        cancel.frame = CGRect(x: bounds.width - 155, y: 42, width: 30, height: 30)
        confirm.frame = CGRect(x: bounds.width - 120, y: 42, width: 104, height: 30)
        for b in inkButtons+[undoInk,redoInk,inkMore,inspect,pin,scroll] { b.isHidden = !markupMode }
        if markupMode {
            for c in [info,hint,redraw,cancel] as [NSView] { c.isHidden = true }
            // Keep copy, overflow and the style menu anchored; fold optional tools into More
            // in priority order without changing the relative order of those still visible.
            let step: CGFloat = bounds.width >= 718 ? 32 : 31
            grip.isHidden = false
            grip.frame = CGRect(x: 4, y: 5, width: 20, height: 34)
            let slots = max(4, Int((bounds.width - 224) / step))
            var x: CGFloat = 25
            func place(_ button: NSView, priority: Int) {
                button.isHidden = priority > slots
                guard !button.isHidden else { return }
                button.frame = CGRect(x: x, y: 7, width: 30, height: 30)
                x += step
            }
            func separate(_ index: Int) {
                dividers[index].isHidden = false
                dividers[index].frame = CGRect(x: x+5, y: 13, width: 1, height: 18)
                x += 12
            }
            let tools: [(SelectionInk.Tool, Int)] = [
                (.move, 1), (.arrow, 5), (.box, 6), (.ellipse, 14), (.line, 13),
                (.pen, 10), (.text, 11), (.counter, 12), (.highlight, 15), (.mask, 2)
            ]
            // In compact mode keep the chosen tool visible together with Move, Mask and Undo.
            let promoted = (tools.first { $0.0 == currentTool }?.1 ?? 0) > slots
            for (tool, priority) in tools {
                let rank = promoted && tool == currentTool ? 4 : priority
                place(inkButtons[tool.rawValue], priority: rank)
            }
            separate(0)
            place(undoInk, priority: 3)
            place(redoInk, priority: 9)
            separate(1)
            place(inspect, priority: promoted ? slots+1 : 4)
            place(pin, priority: 7)
            place(scroll, priority: 8)
            confirm.frame = CGRect(x: bounds.width-75, y: 7, width: 68, height: 30)
            inkMore.frame = CGRect(x: confirm.frame.minX-34, y: 7, width: 30, height: 30)
            customize.isHidden = slots < 16
            customize.frame = CGRect(x: inkMore.frame.minX-34, y: 7, width: 30, height: 30)
            let styleEnd = (customize.isHidden ? inkMore : customize).frame.minX - 4
            styles.frame = CGRect(x: x+4, y: 7, width: max(0, styleEnd-x-4), height: 30)
            styles.isHidden = styles.frame.width < 55
        }
        let header=markupMode ? 44 : Self.compactHeight
        inspectorScroll.isHidden = inspector.isHidden
        inspectorScroll.frame = CGRect(x: 16, y: header, width: bounds.width - 32, height: max(0, bounds.height - header - 12))
        inspector.frame = CGRect(x: 0, y: 0, width: inspectorScroll.contentSize.width, height: SelectionStyleInspector.preferredHeight(for: inspectorScroll.contentSize.width))
    }
    static func swatch(_ style: CaptureStyle) -> NSImage {
        let image = NSImage(size: CGSize(width: 42, height: 28))
        image.lockFocus(); defer { image.unlockFocus() }
        let path = NSBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 42, height: 28), xRadius: 5, yRadius: 5)
        func color(_ value: CaptureCore.RGBColor) -> NSColor { NSColor(srgbRed: value.red, green: value.green, blue: value.blue, alpha: 1) }
        NSGradient(starting: color(style.firstColor), ending: color(style.secondColor))?.draw(in: path, angle: -35)
        NSColor.white.setFill(); NSBezierPath(roundedRect: CGRect(x: 9, y: 6, width: 24, height: 16), xRadius: 2, yRadius: 2).fill()
        if style.windowFrame {
            (style.windowAppearance == .dark ? NSColor.darkGray : .lightGray).setFill()
            NSBezierPath(rect: CGRect(x: 9, y: 18, width: 24, height: 4)).fill()
        }
        return image
    }
}
