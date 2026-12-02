import Foundation

/// Takes over what the standalone Flow Wallpaper app left on this Mac, once
/// per settings domain: its settings (the wallpaper chosen, the sea floor
/// scene, the desktop pictures to put back) and its saved scenes. Copies
/// only: the standalone app's own files stay as they are.
enum WallpaperImport {
    static let standaloneDomain = "local.flowwallpaper"
    static let doneKey = "importedStandalone"

    static var standaloneHome: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FlowWallpaper")
    }

    static func importStandaloneOnce(channel: String, home: URL) {
        guard let own = UserDefaults(suiteName: channel), !own.bool(forKey: doneKey) else { return }
        own.set(true, forKey: doneKey)
        let had = own.persistentDomain(forName: channel) ?? [:]
        for (key, value) in UserDefaults.standard.persistentDomain(forName: standaloneDomain) ?? [:] where had[key] == nil {
            own.set(value, forKey: key)
        }
        let fm = FileManager.default
        let from = standaloneHome.appendingPathComponent("Scenes"), to = home.appendingPathComponent("Scenes")
        guard let scenes = try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) else { return }
        try? fm.createDirectory(at: to, withIntermediateDirectories: true)
        for scene in scenes where scene.pathExtension == "json" {
            let copy = to.appendingPathComponent(scene.lastPathComponent)
            if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: scene, to: copy) }
        }
    }
}
