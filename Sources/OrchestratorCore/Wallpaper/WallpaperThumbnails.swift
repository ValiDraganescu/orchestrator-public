import AppKit
import OrchestratorShared

/// A small still of each wallpaper for the Wallpaper tab's picker, drawn by
/// the helper itself (`FlowWallpaper --snapshot`) and kept in
/// `<home>/thumbs`. Made one at a time, off main, the first time the tab
/// shows; made again when the helper is newer than the picture.
@MainActor
public final class WallpaperThumbnails: ObservableObject {
    public static let shared = WallpaperThumbnails()

    /// By the wallpaper's id (the `scene` control's choice value).
    @Published public private(set) var images: [String: NSImage] = [:]

    private var asked: Set<String> = []
    private var chain: Task<Void, Never>?

    private init() {}

    public func ensure(_ ids: [String]) {
        let new = ids.filter { asked.insert($0).inserted }
        guard !new.isEmpty, let helper = WallpaperController.helperExecutable else { return }
        let before = chain
        let folder = WallpaperController.home.appendingPathComponent("thumbs", isDirectory: true)
        let channel = WallpaperController.channel, home = WallpaperController.home
        chain = Task.detached(priority: .utility) { [weak self] in
            await before?.value
            for id in new {
                let image = await Self.thumbnail(id, helper: helper, folder: folder, channel: channel, home: home)
                guard let image else { continue }
                await self?.keep(image, for: id)
            }
        }
    }

    private func keep(_ image: NSImage, for id: String) { images[id] = image }

    private nonisolated static func thumbnail(_ id: String, helper: URL, folder: URL, channel: String, home: URL) async -> NSImage? {
        let fm = FileManager.default
        let file = folder.appendingPathComponent("scene-\(id).png")
        func date(_ url: URL) -> Date? { (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date }
        let fresh = date(file).map { made in date(helper).map { $0 <= made } ?? true } ?? false
        if !fresh {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var env = ProcessInfo.processInfo.environment
            env[WallpaperWire.channelEnv] = channel
            env[WallpaperWire.homeEnv] = home.path
            // (a few seconds of the wallpaper first: the ones that simulate start empty)
            _ = try? await LoggedProcess.run(helper.path, ["--snapshot", file.path, "--scene", id, "--width", "640", "--height", "400", "--play", "3", "--time", "40"],
                                             environment: env, log: folder.appendingPathComponent("thumbs.log").path, append: true, timeout: 120)
        }
        return NSImage(contentsOf: file)
    }
}
