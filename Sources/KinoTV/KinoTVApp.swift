import SwiftUI

@main
struct KinoTVApp: App {
    @State private var store = TimelineStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                // A photo app belongs on a dark, neutral canvas: a light chrome
                // tints the perceived colour of every image beside it. This is
                // the same choice `KinoApp` makes on the Mac.
                .preferredColorScheme(.dark)
        }
    }
}
