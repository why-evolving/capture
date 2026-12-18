import AppKit
import CaptureCore
import Combine
import SwiftUI

@MainActor
final class AppStore: ObservableObject {
    @Published private(set) var preferences: AppPreferences
    @Published var errorMessage: String?
    @Published var permissionGranted = CGPreflightScreenCaptureAccess()
    @Published var recordingShortcutError: String?
    @Published var shortcutError: String?
    private let url: URL
    private var pendingSave: DispatchWorkItem?
    private let persistence = DispatchQueue(label: "Capture.preferences", qos: .utility)
    private var saveTicket: UInt64 = 0
    private var backupURL: URL?
    @Published private(set) var saveWarning: String?
    var presets: [StylePreset] { StylePreset.builtIns + preferences.customPresets }
    var activeName: String { presets.first(where: { $0.style == preferences.activeStyle })?.name ?? "自定义" }
    var defaultPreset: StylePreset? { presets.first { $0.id == preferences.nextPresetID } }
    var nextAppearance: SelectionAppearance {
        SelectionAppearance(style: captureStyle, enabled: preferences.automaticStyle, name: defaultName, presetID: defaultPreset?.id)
    }
    var followsChoices: Bool { preferences.automaticStyle && preferences.followsPresets }
    var nextStyleLabel: String { preferences.automaticStyle ? "下次截图：" + defaultName : "下次截图不美化" }

    /// Selecting a swatch stages an intent. Only a delivered selection or a direct
    /// editor choice commits it. Late exports cannot roll back a newer selection.
    struct PresetChoice: Equatable {
        let id: String
        fileprivate let generation: UInt64
    }
    private var choiceGeneration: UInt64 = 0
    func stagePreset(_ id: String) -> PresetChoice? {
        guard followsChoices, presets.contains(where: { $0.id == id }) else { return nil }
        choiceGeneration &+= 1
        return PresetChoice(id: id, generation: choiceGeneration)
    }
    func commitPreset(_ choice: PresetChoice?) {
        guard followsChoices, let choice, choice.generation == choiceGeneration,
              presets.contains(where: { $0.id == choice.id }) else { return }
        choiceGeneration &+= 1
        update { $0.lastPresetID = choice.id }
    }
    func followLastPreset() { update { $0.followLastPreset = true } }
    var captureStyle: CaptureStyle { defaultPreset?.style ?? preferences.activeStyle }
    var defaultName: String { defaultPreset?.name ?? activeName }
    var onChange: (() -> Void)?

    init(url: URL? = nil) {
        self.url = url ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Capture/preferences.json")
        if FileManager.default.fileExists(atPath: self.url.path) {
            do { preferences = try PreferencesIO.load(from: self.url) }
            catch {
                preferences = AppPreferences()
                errorMessage = "已使用默认设置，原设置文件会在下次保存前备份。"
                backupURL = self.url.deletingLastPathComponent().appendingPathComponent("preferences-backup-\(UUID().uuidString).json")
            }
        } else { preferences = AppPreferences() }
        // Migrate the existing capture style to an explicit default without losing it.
        if preferences.defaultPresetID == nil {
            if let preset = presets.first(where: { $0.style == preferences.activeStyle }) {
                preferences.defaultPresetID = preset.id
            } else if preferences.customPresets.count < 100 {
                var name = "原有默认样式"
                while presets.contains(where: { $0.name == name }) { name += " 副本" }
                let preset = StylePreset(name: String(name.prefix(40)), style: preferences.activeStyle)
                preferences.customPresets.append(preset); preferences.defaultPresetID = preset.id
            }
        }
    }
    func update(_ body: (inout AppPreferences) -> Void) {
        var next = preferences
        body(&next)
        guard next != preferences else { return }
        guard next.isValid else { errorMessage = "设置参数无效，未应用这次更改。"; return }
        if preferences.automaticStyle != next.automaticStyle || preferences.followsPresets != next.followsPresets ||
            preferences.defaultPresetID != next.defaultPresetID { choiceGeneration &+= 1 }
        preferences = next
        onChange?()
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.persist() }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }
    // Autosaves serialize off the main thread; shutdown waits for the latest snapshot.
    func flush() { persist(wait: true) }
    func persist(wait: Bool = false) {
        pendingSave?.cancel(); pendingSave = nil
        saveTicket &+= 1
        let ticket = saveTicket, value = preferences, path = url, backup = backupURL
        let write: @Sendable () -> String? = {
            do {
                if let backup, !FileManager.default.fileExists(atPath: backup.path),
                   FileManager.default.fileExists(atPath: path.path) {
                    try FileManager.default.copyItem(at: path, to: backup)
                }
                try PreferencesIO.save(value, to: path)
                return nil
            } catch { return "设置未写入，重启后可能丢失更改。" }
        }
        if wait {
            saveWarning = persistence.sync(execute: write)
        } else {
            persistence.async { [weak self] in
                let warning = write()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.saveTicket == ticket else { return }
                    if self.saveWarning != warning { self.saveWarning = warning }
                }
            }
        }
    }
    func useStyle(_ style: CaptureStyle) { update { $0.activeStyle = style } }
    @discardableResult
    func savePreset(name: String, style: CaptureStyle, makeDefault: Bool = false) -> String? {
        guard style.isValid else { errorMessage = "样式参数无效，未保存预设。"; return nil }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard validPresetName(trimmed) else { return nil }
        if preferences.customPresets.count >= 100 { errorMessage = "最多保存 100 套自定义预设。"; return nil }
        let preset = StylePreset(name: trimmed, style: style)
        update { $0.customPresets.append(preset); if makeDefault { $0.defaultPresetID = preset.id; $0.followLastPreset = false } }
        errorMessage = nil
        return preset.id
    }
    func setDefaultPreset(_ id: String) {
        guard let preset = presets.first(where: { $0.id == id }) else { return }
        update { $0.defaultPresetID = id; $0.activeStyle = preset.style; $0.followLastPreset = false }
        errorMessage = nil
    }
    func renamePreset(_ id: String, name: String) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard let index = preferences.customPresets.firstIndex(where: { $0.id == id }), validPresetName(trimmed, excluding: id) else { return }
        update { $0.customPresets[index].name = trimmed }; errorMessage = nil
    }
    func updatePreset(_ id: String, style: CaptureStyle) {
        guard let index = preferences.customPresets.firstIndex(where: { $0.id == id }), style.isValid else { return }
        update { $0.customPresets[index].style = style }; errorMessage = nil
    }
    func deletePreset(_ id: String) {
        guard preferences.customPresets.contains(where: { $0.id == id }) else { return }
        update {
            $0.customPresets.removeAll { $0.id == id }
            if $0.defaultPresetID == id { $0.defaultPresetID = StylePreset.builtIns[0].id }
            if $0.lastPresetID == id { $0.lastPresetID = nil }
        }
        errorMessage = nil
    }
    private func validPresetName(_ name: String, excluding id: String? = nil) -> Bool {
        guard !name.isEmpty else { errorMessage = "请输入预设名称。"; return false }
        guard !presets.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            errorMessage = "已经有同名预设，请换一个名称。"; return false
        }
        return true
    }
    func refreshPermission() { permissionGranted = CGPreflightScreenCaptureAccess() }
    func requestPermission() {
        _ = CGRequestScreenCaptureAccess()
        refreshPermission()
    }
    func openPermissionSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }
}

extension CaptureCore.RGBColor {
    var color: Color { Color(red: red, green: green, blue: blue) }
    init(_ color: Color) {
        let value = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(red: value.redComponent, green: value.greenComponent, blue: value.blueComponent)
    }
}

enum CaptureTheme {
    static let accentNS = NSColor(srgbRed: 0.196, green: 0.404, blue: 0.910, alpha: 1)
    static let accent = Color(nsColor: accentNS)
    // A blue fill under white text and blue type on dark chrome need different contrast.
    static let accentTextNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.56, green: 0.75, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.14, green: 0.34, blue: 0.80, alpha: 1)
    }
    static let accentText = Color(nsColor: accentTextNS)
    static let secondaryAccent = Color(red: 0.31, green: 0.69, blue: 0.86)
    static let brand = LinearGradient(colors: [accent, secondaryAccent], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let border = Color.primary.opacity(0.10)
    static let canvasNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.07, green: 0.085, blue: 0.11, alpha: 1)
            : NSColor(srgbRed: 0.949, green: 0.957, blue: 0.973, alpha: 1)
    }
    static let canvas = Color(nsColor: canvasNS)
    static let chromeNS = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.115, green: 0.13, blue: 0.16, alpha: 1)
            : NSColor(srgbRed: 0.98, green: 0.984, blue: 0.992, alpha: 1)
    }
    static let chrome = Color(nsColor: chromeNS)
    static let surface = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.14, green: 0.16, blue: 0.20, alpha: 1) : .white
    })
}

private typealias ControlHoverState<Value> = SwiftUI.State<Value>

struct CaptureActionStyle: ButtonStyle {
    var primary = false
    var destructive = false
    private var actionColor: Color { destructive ? .red : CaptureTheme.accent }
    @Environment(\.isEnabled) private var enabled
    @ControlHoverState private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10).frame(minHeight: StudioMetrics.height)
            .foregroundStyle(primary ? .white : Color.primary.opacity(0.85))
            .background(primary ? actionColor : (hovered ? CaptureTheme.canvas : CaptureTheme.surface), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: StudioMetrics.radius).strokeBorder(primary ? actionColor : CaptureTheme.border, lineWidth: 1))
            .contentShape(Rectangle()).opacity(!enabled ? 0.4 : (configuration.isPressed ? 0.75 : 1))
            .onHover { hovered = $0 }
    }
}
