import AVKit
import SwiftUI

/// The picture of a video the app's player is playing, on the Audio tab.
/// AVKit's floating controls add full screen and Picture in Picture; the
/// transport stays in `NowPlayingBar`. Leaving the tab only detaches the
/// view: the sound plays on, like any track.
struct PlayerVideoView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player = nil
    }
}
