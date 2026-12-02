import AppKit
import Foundation
import OrchestratorCore

/// The Audio tab's YouTube downloads (`YouTubeDownload`, Core): each pasted
/// link becomes a job that downloads the video as an MP3 of its audio (the
/// default) or as an MP4 into that format's folder, then lands in the
/// folder's playlist group. Several can run at once. The format and each
/// format's folder (~/Music for MP3, ~/Movies for MP4) are kept across
/// launches.
@MainActor
final class YouTubeDownloads: ObservableObject {
    static let shared = YouTubeDownloads()

    struct Job: Identifiable {
        enum State: Equatable {
            case starting
            case installing
            case downloading(Double)
            case converting
            case done(track: UUID?, path: String)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        let format: YouTubeDownload.Format
        var title: String?
        var state: State = .starting

        var isRunning: Bool {
            switch state {
            case .done, .failed: return false
            default: return true
            }
        }
    }

    @Published private(set) var jobs: [Job] = []
    @Published var format: YouTubeDownload.Format = UserDefaults.standard.string(forKey: YouTubeDownloads.formatKey)
        .flatMap(YouTubeDownload.Format.init(rawValue:)) ?? .audio {
        didSet { UserDefaults.standard.set(format.rawValue, forKey: Self.formatKey) }
    }
    @Published private(set) var folders: [YouTubeDownload.Format: String] = Dictionary(
        YouTubeDownload.Format.allCases.map { ($0, UserDefaults.standard.string(forKey: YouTubeDownloads.folderKey($0)) ?? YouTubeDownloads.defaultFolder($0)) },
        uniquingKeysWith: { first, _ in first })

    private static let formatKey = "audioPlayer.downloadFormat"
    private static func folderKey(_ format: YouTubeDownload.Format) -> String {
        format == .audio ? "audioPlayer.downloadFolder" : "audioPlayer.videoDownloadFolder"
    }

    static func defaultFolder(_ format: YouTubeDownload.Format) -> String {
        let directory: FileManager.SearchPathDirectory = format == .audio ? .musicDirectory : .moviesDirectory
        return FileManager.default.urls(for: directory, in: .userDomainMask).first?.path
            ?? (NSHomeDirectory() as NSString).appendingPathComponent(format == .audio ? "Music" : "Movies")
    }

    private init() {}

    func folder(_ format: YouTubeDownload.Format) -> String {
        folders[format] ?? Self.defaultFolder(format)
    }

    func setFolder(_ path: String, for format: YouTubeDownload.Format) {
        folders[format] = path
        UserDefaults.standard.set(path, forKey: Self.folderKey(format))
    }

    /// Starts downloading `url` (a link `YouTubeDownload.videoURL` accepted)
    /// in `format` (default: the picked one) into that format's folder. The
    /// same video already downloading in that format isn't started twice.
    @discardableResult
    func start(_ url: URL, as requested: YouTubeDownload.Format? = nil) -> UUID {
        let format = requested ?? format
        if let running = jobs.first(where: { $0.url == url && $0.format == format && $0.isRunning }) { return running.id }
        let job = Job(url: url, format: format)
        jobs.insert(job, at: 0)
        let id = job.id
        let folder = folder(format)
        Task {
            do {
                let path = try await YouTubeDownload.download(url, as: format, to: folder) { event in
                    Task { @MainActor in YouTubeDownloads.shared.heard(event, for: id) }
                }
                let track = AudioPlaylistStore.shared.addDownloaded(path, folder: folder)
                change(id) {
                    if $0.title == nil { $0.title = ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
                    $0.state = .done(track: track, path: path)
                }
            } catch {
                change(id) { $0.state = .failed("\(error)") }
            }
        }
        return id
    }

    func job(_ id: UUID) -> Job? {
        jobs.first { $0.id == id }
    }

    func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id && !$0.isRunning }
    }

    func clearFinished() {
        jobs.removeAll { !$0.isRunning }
    }

    func chooseFolder(for format: YouTubeDownload.Format) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: folder(format))
        panel.prompt = "Choose"
        panel.message = "Downloaded \(format == .audio ? "MP3s" : "videos") are saved here."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in YouTubeDownloads.shared.setFolder(url.path, for: format) }
        }
    }

    private func heard(_ event: YouTubeDownload.Event, for id: UUID) {
        change(id) { job in
            guard job.isRunning else { return }
            switch event {
            case .installing: job.state = .installing
            case .title(let title): job.title = title
            case .progress(let fraction): job.state = fraction >= 1 ? .converting : .downloading(fraction)
            }
        }
    }

    private func change(_ id: UUID, _ edit: (inout Job) -> Void) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        edit(&jobs[index])
    }
}
