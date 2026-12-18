import AVFoundation
import OrchestratorVideo

/// What the player plays, straight from `edit.json`: the engine's composition
/// of the edit (`OrchestratorVideo`, the same that `orc video render` writes
/// the final file with), so an edit can be watched the moment the agent saves
/// it, and looks as the file will.
enum VideoPreview {
    /// `withLayers` false is the footage view: the recordings as they are,
    /// without the layers, the placement or the transitions.
    @MainActor static func item(edit: VideoEdit, reel: VideoReel, withLayers: Bool) async throws -> (AVPlayerItem, VideoBuild) {
        // The panel never shows more than 1920 pixels across; fewer keeps 60 fps easy.
        let width = min(edit.size.first ?? 1920, 1920)
        let build = try await VideoComposer.build(edit: edit, reel: reel, withLayers: withLayers, width: width)
        let item = AVPlayerItem(asset: build.composition)
        item.videoComposition = build.videoComposition
        item.audioMix = build.audioMix
        return (item, build)
    }
}
