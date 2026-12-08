import SwiftUI

@main
struct KinoApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                // A photo app belongs on a dark, neutral canvas: a light chrome
                // tints the perceived colour of every image beside it. Apple's
                // own viewers do the same.
                .preferredColorScheme(.dark)
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("查看") {
                Button("刷新") { Task { await model.load(model.section) } }
                    .keyboardShortcut("r", modifiers: .command)
            }
        }
    }
}
