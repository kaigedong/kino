import SwiftUI

@main
struct KinoTVApp: App {
    @State private var store = TimelineStore()
    /// What 设置 writes and every screen reads. Injected once, here, so a change
    /// reaches the grid behind the settings tab without a relaunch.
    @State private var settings = AppSettings()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(settings)
                // A photo app belongs on a dark, neutral canvas: a light chrome
                // tints the perceived colour of every image beside it. This is
                // the same choice `KinoApp` makes on the Mac.
                .preferredColorScheme(.dark)
        }
    }
}
