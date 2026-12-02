import Foundation
import ServiceManagement

/// Orchestrator as a login item (`SMAppService.mainApp`), so the launcher's
/// hotkey works from the moment the Mac is on. macOS lists it in System
/// Settings ▸ General ▸ Login Items, where the user can remove it too.
/// The calls talk to a system service: off main.
public enum LoginItem {
    public static func isOn() async -> Bool {
        await Task.detached { SMAppService.mainApp.status == .enabled }.value
    }

    /// Nil when it worked, else what macOS said.
    public static func set(_ on: Bool) async -> String? {
        await Task.detached {
            do {
                if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value
    }
}
