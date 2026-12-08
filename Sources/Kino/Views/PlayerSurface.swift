import AVKit
import SwiftUI

/// An `AVPlayerView` behind SwiftUI.
///
/// SwiftUI's own `VideoPlayer` aborts the process on this SDK: the crash is
/// inside `_AVKit_SwiftUI` while initialising the generic metadata for its view
/// type, before any of this app's code runs. `AVPlayerView` is the same player
/// without that wrapper layer, so it is the direct replacement rather than a
/// workaround.
struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
