import SwiftUI
import AppKit
import CaptureCore
private typealias SettingsState<Value> = SwiftUI.State<Value>

struct WelcomeView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var app: AppController
    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 12) {
                Image(systemName: "viewfinder").font(.system(size: 32, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 68, height: 68).background(CaptureTheme.brand, in: RoundedRectangle(cornerRadius: 18))
                Text("欢迎使用 Capture").font(.system(size: 24, weight: .semibold))
                Text("从菜单栏开始，或使用快捷键。").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                keyRow("区域截图", symbol: "viewfinder", shortcut: store.preferences.shortcut.display)
                Divider()
                keyRow("录视频或 GIF", symbol: "record.circle", shortcut: app.recording.options.shortcut.display)
            }.settingsSurface()

            VStack(alignment: .leading, spacing: 8) {
                StudioLabel(store.permissionGranted ? "屏幕录制权限已就绪" : "允许 Capture 读取屏幕",
                    systemImage: store.permissionGranted ? "checkmark.shield" : "lock.shield")
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(CaptureTheme.accentText)
                Text(store.permissionGranted
                     ? "单击选中窗口，或拖动框选。打开自动美化后，默认沿用上次选中的预设。"
                     : "截图和录屏需要系统授权。允许后重新打开 Capture。已授权却仍无法使用？在系统设置里移除旧条目，再添加当前应用。")
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                Button("试调样式") { app.showStyleEditor() }
                Spacer()
                if store.permissionGranted {
                    Button("截一张测试图") { app.captureTestWindow() }
                    Button("开始截图") { app.beginCapture() }.buttonStyle(CaptureActionStyle(primary: true))
                } else {
                    Button("打开系统设置") { store.openPermissionSettings() }
                    Button("允许屏幕录制") { store.requestPermission() }.buttonStyle(CaptureActionStyle(primary: true))
                }
            }
        }.padding(36).frame(width: 530, height: 540).background(CaptureTheme.chrome)
            .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
    }

    private func keyRow(_ title: String, symbol: String, shortcut: String) -> some View {
        HStack {
            StudioLabel(title, systemImage: symbol).font(.system(size: 13, weight: .medium))
            Spacer()
            Text(shortcut).font(.system(size: 14, weight: .medium, design: .rounded))
                .padding(.horizontal, 12).frame(minWidth: 76, minHeight: 28)
                .background(CaptureTheme.canvas, in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private extension View {
    func settingsSurface() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(16)
            .background(CaptureTheme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CaptureTheme.border))
    }
}

struct SettingsView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var app: AppController
    var initialSection = 0
    @SettingsState private var section = 0
    private func presentation<T>(_ key: WritableKeyPath<PresentationOptions,T>) -> Binding<T> {
        Binding(get: { (store.preferences.presentation ?? PresentationOptions())[keyPath:key] }, set: { value in
            store.update { var options = $0.presentation ?? PresentationOptions(); options[keyPath:key] = value; $0.presentation = options }
        })
    }
    private func history<T>(_ key: WritableKeyPath<HistoryOptions,T>) -> Binding<T> {
        Binding(get: { (store.preferences.localHistory ?? HistoryOptions())[keyPath:key] }, set: { value in
            store.update { var options = $0.localHistory ?? HistoryOptions(); options[keyPath:key] = value; $0.localHistory = options }
            app.library.configure(store.preferences.localHistory ?? HistoryOptions())
        })
    }
    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("设置").font(.system(size: 20, weight: .semibold))
                    Spacer()
                    Text("Capture " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""))
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                CaptureSegments("设置分类", selection: $section, options: [(0, "通用"), (1, "截后浮层"), (2, "外观"), (3, "本地历史")])
            }.padding(.horizontal, 24).padding(.vertical, 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch section {
                    case 1: thumbnail
                    case 2: appearance
                    case 3: localHistory
                    default: general
                    }
                    if let error = store.errorMessage { Text(error).foregroundStyle(.orange) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 24).padding(.bottom, 20)
            }.id(section)
            Divider()
            HStack(spacing: 8) {
                StudioLabel(store.permissionGranted ? "屏幕录制已允许" : "需要屏幕录制权限",
                            systemImage: store.permissionGranted ? "checkmark.shield" : "lock.shield")
                    .foregroundStyle(store.permissionGranted ? Color.secondary : Color.orange)
                Button { store.refreshPermission() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 28, height: 28)
                }.buttonStyle(.plain).help("刷新权限状态").accessibilityLabel("刷新权限状态")
                Spacer()
                Button("系统设置") { store.openPermissionSettings() }
                Button { app.showHelp() } label: { StudioLabel("帮助", systemImage: "questionmark.circle") }
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(minWidth: 520, minHeight: 420)
        .font(.system(size: 12)).background(CaptureTheme.chrome)
        .buttonStyle(CaptureActionStyle()).tint(CaptureTheme.accent)
        .onAppear { section = initialSection }
    }

    private var general: some View {
        Group {
            VStack(alignment: .leading, spacing: 12) {
                heading("快捷键", symbol: "keyboard")
                shortcutRow("区域截图", shortcut: store.preferences.shortcut, defaultValue: .defaultCapture, apply: app.setShortcut)
                shortcutRow("录屏与停止", shortcut: app.recording.options.shortcut, defaultValue: .defaultRecording, apply: app.setRecordingShortcut)
                note(app.recordingShortcut ? "松开组合键完成录入，按 Esc 取消。两组快捷键已暂停。" : "点快捷键后按组合键，至少包含 ⌘、⌥ 或 ⌃。录屏沿用上次格式。")
                if let error = store.shortcutError { Text(error).foregroundStyle(.orange) }
                if let error = store.recordingShortcutError { Text(error).foregroundStyle(.orange) }
            }.settingsSurface()

            VStack(alignment: .leading, spacing: 12) {
                heading("选区方式", symbol: "viewfinder")
                modeRow("截图", hint: (store.preferences.captureOptions ?? CaptureOptions()).allowsSelectionAdjustment
                        ? "调整范围或添加标记，回车复制。" : "拖选松手即复制；单击窗口或按住 ⌥ 松手可调整。") {
                    SelectionModePicker(store: store)
                }
                Divider()
                modeRow("录屏", hint: RecordingStartPicker.hint(adjusted: app.recording.options.allowsRecordingAdjustment)) {
                    RecordingStartPicker(controller: app.recording).disabled(app.recording.isBusy)
                }
                Button("录屏设置与最近作品…") { app.showRecordingSettings() }
                    .buttonStyle(.plain).foregroundStyle(CaptureTheme.accentText).frame(minHeight: 24)
            }.settingsSurface()
            LoginItemSettingsView(controller: app.loginItem)
        }
    }

    private func heading(_ title: String, symbol: String) -> some View {
        StudioLabel(title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
    }
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }
    private func shortcutRow(_ label: String, shortcut: Shortcut, defaultValue: Shortcut,
                             apply: @escaping (Shortcut) -> String?) -> some View {
        HStack(spacing: 8) {
            Text(label)
            Spacer()
            ShortcutRecorder(title: label + "快捷键", shortcut: shortcut, onChange: apply, onRecordingChange: app.setShortcutRecording)
                .frame(width: 168, height: StudioMetrics.height)
            Button("恢复默认") { _ = apply(defaultValue) }
                .accessibilityLabel("恢复默认" + label + "快捷键")
                .disabled(app.recordingShortcut || shortcut.hasSameKeys(as: defaultValue))
        }.disabled(app.recording.isBusy)
    }
    private func modeRow<Content: View>(_ title: String, hint: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                content().frame(width: 244)
            }
            note(hint)
        }
    }

    private func switchRow(_ title: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack {
            heading(title, symbol: symbol)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }.frame(minHeight: 28)
    }

    private var thumbnail: some View {
        VStack(alignment: .leading, spacing: 12) {
            switchRow("显示截后缩略图", symbol: "rectangle.on.rectangle", isOn: Binding(get: { store.preferences.showThumbnail }, set: { new in store.update { $0.showThumbnail = new } }))
            Divider()
            Group {
                HStack {
                    Text("停留时间")
                    Spacer()
                    CaptureChoice("停留时间", selection: presentation(\.thumbnailSeconds),
                                  options: [(3,"3 秒"),(6,"6 秒"),(10,"10 秒"),(0,"手动关闭")]).frame(width: 244)
                }
                HStack {
                    Text("显示位置")
                    Spacer()
                    CaptureSegments("显示位置", selection: presentation(\.corner),
                        options: [ThumbnailCorner.topLeft, .topRight, .bottomLeft, .bottomRight].map { ($0, $0.label) }).frame(width: 244)
                }
            }.disabled(!store.preferences.showThumbnail)
            note("鼠标悬停或打开菜单时暂停计时。收起后可从菜单栏恢复。")
        }.settingsSurface()
    }

    private var appearance: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                heading("界面主题", symbol: "circle.lefthalf.filled")
                Spacer()
                CaptureSegments("界面主题", selection: presentation(\.theme),
                    options: AppTheme.allCases.map { ($0, $0.label) }).frame(width: 244)
            }
            Divider()
            switchRow("减少动态效果", symbol: "figure.walk.motion", isOn: presentation(\.reduceMotion))
            note("随系统设置减少动画。开启后，GIF 预览停在首帧，点击播放才会动。")
        }.settingsSurface()
    }

    private var localHistory: some View {
        VStack(alignment: .leading, spacing: 12) {
            switchRow("自动保存可编辑历史", symbol: "clock.arrow.circlepath", isOn: history(\.enabled))
            note("历史保存在本机，包含未经遮挡的原图和编辑信息。关闭只停止新增，不删除已有记录。")
            Divider()
            HStack {
                Text("保留时间")
                Spacer()
                CaptureSegments("保留时间", selection: history(\.retentionDays), options: [(7, "7 天"), (30, "30 天")]).frame(width: 244)
            }
            note("最多保留 32 张或 256 MB，收藏也计入上限。可在截图库中清空。")
            Button("打开截图库") { app.showRecent() }
        }.settingsSurface()
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let title: String
    let shortcut: Shortcut
    let onChange: (Shortcut) -> String?
    let onRecordingChange: (Bool) -> Void
    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(title)
        view.toolTip = "点击后按组合键，Esc 取消"
        view.setAccessibilityHelp("按下后输入组合键，松手完成，Esc 取消")
        return view
    }
    func updateNSView(_ nsView: RecorderView, context: Context) {
        nsView.enabled = context.environment.isEnabled
        nsView.updateShortcut(shortcut)
        nsView.onChange = onChange; nsView.onRecordingChange = onRecordingChange
    }
    static func dismantleNSView(_ nsView: RecorderView, coordinator: ()) { nsView.endRecording() }
}
