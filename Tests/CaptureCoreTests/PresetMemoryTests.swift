import Foundation
import Testing
@testable import CaptureCore

@Test(arguments: [false, true])
func legacyPinnedPresetIsTheSeedNotTheLastEditedStyle(automatic: Bool) throws {
    var old = AppPreferences()
    old.automaticStyle = automatic
    old.defaultPresetID = StylePreset.builtIns[3].id
    old.activeStyle = StylePreset.builtIns[1].style
    let json = try JSONEncoder().encode(old)
    let keys = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
    #expect(keys["followLastPreset"] == nil && keys["lastPresetID"] == nil)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try json.write(to: file)
    var migrated = try PreferencesIO.load(from: file)
    #expect(migrated.automaticStyle == automatic)
    #expect(migrated.followsPresets && migrated.nextPresetID == old.defaultPresetID)
    migrated.automaticStyle = true
    migrated.lastPresetID = StylePreset.builtIns[2].id
    migrated.followLastPreset = false
    #expect(migrated.nextPresetID == old.defaultPresetID)
    migrated.followLastPreset = true
    #expect(migrated.nextPresetID == StylePreset.builtIns[2].id)
}

@Test func lastPresetSurvivesDuplicateAppearancesAndStaleBookmarks() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("settings.json")
    let pinned = StylePreset.builtIns[4]
    let first = StylePreset(name: "演示 A", style: pinned.style)
    var second = StylePreset(name: "演示 B", style: first.style)
    var settings = AppPreferences()
    settings.defaultPresetID = pinned.id
    settings.customPresets = [first, second]
    settings.lastPresetID = second.id
    try PreferencesIO.save(settings, to: url)
    var value = try PreferencesIO.load(from: url)
    second.name = "改名"; second.style.radius = 0
    value.customPresets = [second, first]
    #expect(value.customPresets.first { $0.id == value.nextPresetID } == second)
    value.customPresets = [first]
    #expect(!value.isValid)
    try JSONEncoder().encode(value).write(to: url)
    let stale = try PreferencesIO.load(from: url)
    #expect(stale.nextPresetID == pinned.id && stale.lastPresetID == nil)
    #expect(stale.customPresets == [first])

    value.defaultPresetID = "removed"
    value.automaticStyle = false
    try JSONEncoder().encode(value).write(to: url)
    let bothStale = try PreferencesIO.load(from: url)
    #expect(bothStale.nextPresetID == StylePreset.builtIns[0].id && !bothStale.automaticStyle)
    #expect(bothStale.customPresets == [first])
    value.lastPresetID = first.id
    try JSONEncoder().encode(value).write(to: url)
    #expect(try PreferencesIO.load(from: url).nextPresetID == first.id)
    try Data(repeating: 32, count: 2 * 1024 * 1024 + 1).write(to: url)
    #expect(throws: (any Error).self) { try PreferencesIO.load(from: url) }
}
