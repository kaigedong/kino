// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Kino",
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Kino",
            path: "Sources/Kino",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
