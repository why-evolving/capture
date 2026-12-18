import AppKit
import SwiftUI
import CaptureCore

struct MenuView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var app: AppController
    private var delay: Int { store.preferences.captureOptions?.delay ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "viewfinder").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 26, height: 26)
                    .background(CaptureTheme.brand, in: RoundedRectangle(cornerRadius: 8))
                Text("Capture").font(.system(size: 15, weight: .semibold))
                Spacer()
                icon("使用指南", "questionmark.circle") { app.showHelp() }
                icon("设置", "gearshape") { app.showSettings() }
            }
            screenshotActions
            recordingActions
            if let error = store.recordingShortcutError {
                Text("录屏快捷键：" + error).font(.system(size: 11)).foregroundStyle(.orange)
            }
            presetControls
            if !store.permissionGranted {
                Button { app.showWelcome() } label: { StudioLabel("允许屏幕录制", systemImage: "lock.shield") }
            }
            if let warning = store.saveWarning {
                HStack {
                    Text(warning).font(.system(size: 11)).foregroundStyle(.orange)
                    Button("重试") { store.persist() }.fixedSize()
                }
            }
            if let error = store.shortcutError ?? store.errorMessage {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                menuRow("继续编辑上一张", symbol: "pencil", disabled: app.lastDocument == nil) { app.showLastDocument() }
                menuRow("最近截图", symbol: "clock.arrow.circlepath", detail: "\(app.recentDocuments.count)") { app.showRecent() }
                menuRow("最近录屏与 GIF", symbol: "film", disabled: !app.canStartCapture) { app.showRecordingSettings(recent: true) }
                menuRow("恢复截后缩略图", symbol: "rectangle.on.rectangle", disabled: app.lastDocument == nil) { app.restoreThumbnail() }
                menuRow("打开图片或项目…", symbol: "photo.on.rectangle", disabled: filesBusy) { app.openImage() }
                menuRow("从剪贴板打开", symbol: "clipboard") { app.importClipboard() }
                menuRow("拼接多张图片…", symbol: "rectangle.stack", disabled: filesBusy) { app.combineImages() }
            }
            Divider()
            HStack(spacing: 8) {
                PinMenu(pins: app.pins).disabled(app.busy)
                Spacer()
                Button { NSApplication.shared.terminate(nil) } label: {
                    StudioLabel("退出", systemImage: "power").frame(height: 28)
                }.buttonStyle(.plain)
            }.padding(.horizontal, 6).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(width: 324)
        .background(CaptureTheme.chrome).buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }

    private var filesBusy: Bool { app.choosingFiles || app.busy || app.recording.isBusy || app.recording.fileBusy }
    private var screenshotActions: some View {
        VStack(spacing: 8) {
            Button {
                if app.isScrolling { app.finishScrollingCapture() }
                else if app.busy { app.cancelCapture() }
                else { app.beginCapture() }
            } label: {
                HStack(spacing: 8) {
                    StudioLabel(app.isScrolling ? "结束并复制" : (app.busy ? "取消截图" : "区域截图"),
                        systemImage: app.isScrolling ? "checkmark" : (app.busy ? "xmark" : "viewfinder"))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(store.preferences.shortcut.display).monospacedDigit()
                        .padding(.horizontal, 6).frame(height: 22).background(.white.opacity(0.16), in: RoundedRectangle(cornerRadius: 5))
                }.frame(height: 38)
            }.buttonStyle(CaptureActionStyle(primary: true))
                .disabled((!app.busy && !app.canStartCapture) || (app.isScrolling && app.scrollFrameCount == 0))
            if app.isScrolling { Button("取消长截图，不复制") { app.cancelCapture() } }
            HStack(spacing: 8) {
                Button { app.beginCapture(.window) } label: { StudioLabel("窗口", systemImage: "macwindow").frame(maxWidth: .infinity) }
                Button { app.beginCapture(.fullScreen) } label: { StudioLabel("全屏", systemImage: "display").frame(maxWidth: .infinity) }
                Button { app.beginCapture(.scrolling) } label: { StudioLabel("长截图", systemImage: "scroll").frame(maxWidth: .infinity) }
            }.disabled(!app.canStartCapture)
            HStack(spacing: 8) {
                SelectionModePicker(store: store)
                Menu {
                    Picker("截图倒计时", selection: Binding(get: { store.preferences.captureOptions?.delay ?? 0 }, set: { value in
                        store.update { var options = $0.captureOptions ?? CaptureOptions(); options.delay = value; $0.captureOptions = options }
                    })) { Text("立即截图").tag(0); Text("3 秒").tag(3); Text("5 秒").tag(5); Text("10 秒").tag(10) }
                    Toggle("包含鼠标指针", isOn: Binding(get: { store.preferences.captureOptions?.includeCursor ?? false }, set: { value in
                        store.update { var options = $0.captureOptions ?? CaptureOptions(); options.includeCursor = value; $0.captureOptions = options }
                    }))
                    Toggle("新截图复制前检查隐私", isOn: Binding(get: { store.preferences.captureOptions?.reviewPrivacy ?? false }, set: { value in
                        store.update { var options = $0.captureOptions ?? CaptureOptions(); options.reviewPrivacy = value; $0.captureOptions = options }
                    }))
                    Button("重复上次区域") { app.beginCapture(.previous) }.disabled(!app.canRepeatCapture)
                } label: {
                    if delay == 0 {
                        Image(systemName: "ellipsis").frame(width: 12)
                    } else {
                        Text("\(delay)s").monospacedDigit().foregroundStyle(CaptureTheme.accentText)
                    }
                }
                .menuIndicator(.hidden).fixedSize()
                .help("截图倒计时、鼠标指针、隐私检查与重复区域").accessibilityLabel("更多截图选项")
            }
        }
    }

    @ViewBuilder private var recordingActions: some View {
        if app.recording.isBusy {
            HStack(spacing: 8) {
                Button { app.showRecording() } label: {
                    StudioLabel(app.recording.stateLabel + " · " + app.recording.elapsedLabel, systemImage: "record.circle.fill")
                        .monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                }
                if app.recording.isRecording {
                    Button(app.recording.phase == .paused ? "继续" : "暂停") { app.recording.togglePause() }
                    Button("停止") { Task { await app.recording.finish() } }
                        .buttonStyle(CaptureActionStyle(primary: true, destructive: true)).help("停止并保存录屏")
                }
            }
        } else {
            HStack(spacing: 8) {
                ForEach(RecordingFormat.allCases, id: \.self) { format in
                    Button { app.showRecording(format) } label: {
                        HStack(spacing: 4) {
                            StudioLabel(format == .gif ? "录 GIF" : "录视频", systemImage: format == .gif ? "repeat" : "record.circle")
                            Spacer(minLength: 0)
                            if (format == .gif) == app.recording.options.isGIF {
                                Text(app.recording.options.shortcut.display).font(.system(size: 11)).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth: .infinity)
                    }
                }.disabled(!app.canStartCapture)
                Button { app.showRecordingSettings() } label: {
                    Image(systemName: "slider.horizontal.3").frame(width: 12)
                }.disabled(!app.canStartCapture).help("录屏设置与最近作品").accessibilityLabel("录屏设置与最近作品")
            }
        }
    }

    private var presetControls: some View {
        VStack(spacing: 10) {
            HStack {
                StudioLabel("自动美化", systemImage: "wand.and.stars").font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("自动美化", isOn: Binding(get: { store.preferences.automaticStyle },
                    set: { value in store.update { $0.automaticStyle = value } }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            HStack(spacing: 8) {
                NextPresetPicker(store: store)
                Button("预设库") { app.showPresets() }.fixedSize()
            }
        }.padding(12)
            .background(CaptureTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
            .help(store.nextStyleLabel)
    }

    private func icon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 14)).frame(width: 28, height: 28) }
            .buttonStyle(MenuCommandStyle()).help(title).accessibilityLabel(title)
    }

    private func menuRow(_ title: String, symbol: String, detail: String? = nil, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 16).foregroundStyle(.secondary).accessibilityHidden(true)
                Text(title)
                Spacer()
                if let detail { Text(detail).monospacedDigit().foregroundStyle(.secondary) }
            }.padding(.horizontal, 8).frame(height: 28)
        }.buttonStyle(MenuCommandStyle()).font(.system(size: 12)).disabled(disabled)
    }
}

private typealias MenuHover<Value> = SwiftUI.State<Value>
private struct MenuCommandStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @MenuHover private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
            .background(CaptureTheme.accent.opacity(enabled && hovered ? (configuration.isPressed ? 0.16 : 0.08) : 0),
                        in: RoundedRectangle(cornerRadius: 7))
            .opacity(enabled ? 1 : 0.45).onHover { hovered = $0 }
    }
}

struct SelectionModePicker: View {
    @ObservedObject var store: AppStore
    var body: some View {
        CaptureSegments("选区确认方式", selection: Binding(
            get: { (store.preferences.captureOptions ?? CaptureOptions()).allowsSelectionAdjustment },
            set: { value in
                store.update {
                    var options = $0.captureOptions ?? CaptureOptions()
                    options.adjustBeforeCapture = value
                    $0.captureOptions = options
                }
            }
        ), options: [(false, "快速截图"), (true, "框选调整")])
    }
}

/// Keep the last-used option and all pinned choices in one native menu.
struct NextPresetPicker: NSViewRepresentable {
    @ObservedObject var store: AppStore
    func makeCoordinator() -> Coordinator { Coordinator(store) }
    func makeNSView(context: Context) -> CapturePopup {
        let popup = CapturePopup(frame: .zero, pullsDown: false)
        popup.target = context.coordinator
        popup.action = #selector(Coordinator.choose(_:))
        popup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        popup.setAccessibilityLabel("截图默认预设")
        return popup
    }
    func updateNSView(_ popup: CapturePopup, context: Context) {
        let preferences = store.preferences
        let presets = store.presets
        let last = presets.first { $0.id == (preferences.lastPresetID ?? preferences.defaultPresetID) }
        let title = "沿用上次 · " + (last?.name ?? store.activeName)
        if popup.itemTitles.first != title || context.coordinator.items != presets {
            context.coordinator.items = presets
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: "固定使用"))
            for preset in presets {
                let item = menu.addItem(withTitle: preset.name, action: nil, keyEquivalent: "")
                item.representedObject = preset.id
                item.image = SelectionToolbar.swatch(preset.style)
            }
            popup.menu = menu
        }
        let fixed = presets.firstIndex { $0.id == preferences.defaultPresetID }.map { $0 + 3 }
        popup.selectItem(at: preferences.followsPresets ? 0 : (fixed ?? 0))
        popup.appearance = NSAppearance(named: context.environment.colorScheme == .dark ? .darkAqua : .aqua)
        popup.toolTip = store.nextStyleLabel + (preferences.followsPresets ? " · 记住主动选择的预设" : " · 固定使用")
        popup.setAccessibilityValue(popup.toolTip)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CapturePopup, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 190, height: StudioMetrics.height)
    }
    @MainActor final class Coordinator: NSObject {
        private let store: AppStore
        var items: [StylePreset] = []
        init(_ store: AppStore) { self.store = store }
        @objc func choose(_ popup: NSPopUpButton) {
            if popup.indexOfSelectedItem == 0 { store.followLastPreset() }
            else if let id = popup.selectedItem?.representedObject as? String { store.setDefaultPreset(id) }
        }
    }
}
