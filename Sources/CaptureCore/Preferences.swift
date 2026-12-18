import Foundation

public struct Shortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var keyLabel: String
    public init(keyCode: UInt32, modifiers: UInt32, keyLabel: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.keyLabel = keyLabel
    }
    // Carbon commandKey | shiftKey. This does not alter the system screenshot shortcuts.
    public static let defaultCapture = Shortcut(keyCode: 19, modifiers: (1 << 8) | (1 << 9), keyLabel: "2")
    public var display: String {
        ((modifiers & (1 << 12)) != 0 ? "⌃" : "") +
        ((modifiers & (1 << 11)) != 0 ? "⌥" : "") +
        ((modifiers & (1 << 9)) != 0 ? "⇧" : "") +
        ((modifiers & (1 << 8)) != 0 ? "⌘" : "") + keyLabel
    }
    public var isValid: Bool {
        let allowedModifiers: UInt32 = (1 << 8) | (1 << 9) | (1 << 11) | (1 << 12)
        let requiredModifiers: UInt32 = (1 << 8) | (1 << 11) | (1 << 12)
        guard keyCode <= 127, !keyLabel.isEmpty, keyLabel.count <= 16 else { return false }
        return modifiers & ~allowedModifiers == 0 && modifiers & requiredModifiers != 0
    }
}

public struct CaptureOptions: Codable, Equatable, Sendable {
    public var delay = 0
    public var includeCursor = false
    // Optional for settings written before adjustable selection was introduced.
    public var adjustBeforeCapture: Bool? = nil
    public var fixedSize: CapturePixelSize? = nil
    public var reviewPrivacy: Bool? = nil
    // Older nil values now resolve to the adjustable workflow; explicit quick mode is preserved.
    public var allowsSelectionAdjustment: Bool { adjustBeforeCapture ?? true }
    public init() {}
    public var isValid: Bool { [0, 3, 5, 10].contains(delay) && (fixedSize?.isValid ?? true) }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    public var version = 1
    public var automaticStyle = true
    public var activeStyle = CaptureStyle()
    public var customPresets: [StylePreset] = []
    public var shortcut = Shortcut.defaultCapture
    public var showThumbnail = true
    public var hasLaunched = false
    public var saveDirectory: String? = nil
    public var captureOptions: CaptureOptions? = nil
    public var defaultPresetID: String? = nil
    // A missing preference keeps an older user's pinned preset until an explicit choice.
    public var followLastPreset: Bool? = nil
    public var lastPresetID: String? = nil
    public var followsPresets: Bool { followLastPreset != false }
    public var nextPresetID: String? { followsPresets ? lastPresetID ?? defaultPresetID : defaultPresetID }
    public var presentation: PresentationOptions? = nil
    public var localHistory: HistoryOptions? = nil
    public var recording: RecordingOptions? = nil
    public init() {}
    public var isValid: Bool { PreferencesIO.valid(self) }
}

public enum PreferencesIO {
    private static let maximumBytes = 2 * 1024 * 1024
    public static func load(from url: URL) throws -> AppPreferences {
        let data = try BoundedFile.read(url, limit: maximumBytes)
        var value = try JSONDecoder().decode(AppPreferences.self, from: data)
        // A stale bookmark must not reset the user's unrelated settings.
        let ids = Set((StylePreset.builtIns + value.customPresets).map(\.id))
        if let id = value.defaultPresetID, !ids.contains(id) {
            value.defaultPresetID = StylePreset.builtIns[0].id
        }
        if let id = value.lastPresetID, !ids.contains(id) {
            value.lastPresetID = nil
        }
        guard valid(value) else { throw CaptureFailure.persistence("设置文件包含无效参数") }
        return value
    }
    public static func valid(_ value: AppPreferences) -> Bool {
        (value.recording?.isValid ?? true) && (value.recording == nil || !value.recording!.shortcut.hasSameKeys(as: value.shortcut)) && (value.presentation?.isValid ?? true) && (value.localHistory?.isValid ?? true) && value.version == 1 && value.activeStyle.isValid && value.shortcut.isValid && (value.captureOptions?.isValid ?? true) &&
        (value.defaultPresetID == nil || (StylePreset.builtIns + value.customPresets).contains(where: { $0.id == value.defaultPresetID })) &&
        (value.lastPresetID == nil || (StylePreset.builtIns + value.customPresets).contains(where: { $0.id == value.lastPresetID })) &&
        value.customPresets.count <= 100 &&
        Set(value.customPresets.map(\.id)).count == value.customPresets.count &&
        value.customPresets.allSatisfy { preset in
            !preset.id.isEmpty && preset.id.utf8.count <= 256 && !preset.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && preset.name.count <= 40 &&
            !preset.isBuiltIn && preset.style.isValid && !StylePreset.builtIns.contains(where: { $0.id == preset.id })
        }
    }
    public static func save(_ preferences: AppPreferences, to url: URL) throws {
        guard valid(preferences) else { throw CaptureFailure.persistence("不能保存无效设置") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(preferences)
        guard data.count <= maximumBytes else { throw CaptureFailure.persistence("设置文件过大，未覆盖原有设置。") }
        try data.write(to: url, options: .atomic)
    }
}
