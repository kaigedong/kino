import AVKit
import SwiftUI

/// Plays a Live Photo's motion clip: no controls, no chrome, aspect fitted.
///
/// Separate from `PlayerSurface` because the two jobs differ. A video wants
/// transport controls and a way back; a Live Photo's motion is a two-second
/// flourish that should not offer to be scrubbed.
struct MotionSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.allowsPictureInPicturePlayback = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
