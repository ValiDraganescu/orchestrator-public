import AppKit
import SwiftUI
import OrchestratorUI
import OrchestratorCore

/// The icons projects ship (`ProjectIconLocator`), looked up once per
/// project per app launch, off the main thread.
@MainActor
final class ProjectIconCache: ObservableObject {
    static let shared = ProjectIconCache()

    @Published private(set) var images: [String: NSImage] = [:]
    private var scanned: Set<String> = []

    /// Look up `cwd`'s icon unless this launch already did. Call from
    /// `.task`, never from `body`.
    func ensure(_ cwd: String) {
        guard scanned.insert(cwd).inserted else { return }
        Task.detached(priority: .utility) {
            guard let path = ProjectIconLocator.locate(in: cwd),
                  let image = NSImage(contentsOfFile: path),
                  image.isValid, image.size.width > 0 else { return }
            Log.info("ProjectIcons: \(cwd) → \(path)")
            await MainActor.run { ProjectIconCache.shared.images[cwd] = image }
        }
    }
}

/// A project's icon: the one it ships, else its letter badge.
struct ProjectIconBadge: View {
    @ObservedObject var root: RootProject
    var size: CGFloat = 22
    @ObservedObject private var icons = ProjectIconCache.shared

    var body: some View {
        Group {
            if let image = icons.images[root.cwd] {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
            } else {
                LetterBadge(letter: root.badgeLetter, color: root.badgeColor, size: size)
            }
        }
        .task(id: root.cwd) { icons.ensure(root.cwd) }
    }
}
