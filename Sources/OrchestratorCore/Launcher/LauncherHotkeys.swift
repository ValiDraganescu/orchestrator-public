import Foundation
import OrchestratorShared

/// A key with its modifiers, as Carbon's `RegisterEventHotKey` takes them.
public struct LauncherHotkey: Codable, Equatable, Sendable {
    public var keyCode: Int
    /// Carbon mask: cmdKey 256, shiftKey 512, optionKey 2048, controlKey 4096.
    public var modifiers: Int
    /// As shown: "⌃⌥←".
    public var display: String

    public init(keyCode: Int, modifiers: Int, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }

    /// Stored for a hotkey the user removed, so the default doesn't come back.
    static let none = LauncherHotkey(keyCode: -1, modifiers: 0, display: "")
}

/// The launcher's hotkeys by id: `launcher` opens it, `window.<command>`
/// runs a window layout from anywhere. One JSON value in `UserDefaults`
/// (`launcherHotkeys`).
public enum LauncherHotkeys {
    static let key = "launcherHotkeys"
    public static let launcherID = "launcher"
    public static let changed = Notification.Name("LauncherHotkeysChanged")

    public static func id(for command: WindowCommand) -> String { "window.\(command.rawValue)" }

    /// ⌘Space; the Lab runs beside the daily driver and takes ⌃⌥Space.
    public static var defaultLauncher: LauncherHotkey {
        AppFlavor.isLab
            ? LauncherHotkey(keyCode: 49, modifiers: 4096 | 2048, display: "⌃⌥Space")
            : LauncherHotkey(keyCode: 49, modifiers: 256, display: "⌘Space")
    }

    static func stored() -> [String: LauncherHotkey] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let map = try? JSONDecoder().decode([String: LauncherHotkey].self, from: data) else { return [:] }
        return map
    }

    public static func hotkey(_ id: String) -> LauncherHotkey? {
        if let stored = stored()[id] { return stored.keyCode < 0 ? nil : stored }
        return id == launcherID ? defaultLauncher : nil
    }

    /// Every hotkey that is set, by id.
    public static func all() -> [String: LauncherHotkey] {
        var map = stored().filter { $0.value.keyCode >= 0 }
        if stored()[launcherID] == nil { map[launcherID] = defaultLauncher }
        return map
    }

    /// Nil removes it. A combination another id holds moves to this one.
    public static func set(_ hotkey: LauncherHotkey?, for id: String) {
        var map = stored()
        if let hotkey {
            for (other, value) in map where other != id && value.keyCode == hotkey.keyCode && value.modifiers == hotkey.modifiers {
                map[other] = LauncherHotkey.none
            }
            map[id] = hotkey
        } else {
            map[id] = LauncherHotkey.none
        }
        if let data = try? JSONEncoder().encode(map) { UserDefaults.standard.set(data, forKey: key) }
        NotificationCenter.default.post(name: changed, object: nil)
    }
}
