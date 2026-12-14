// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kiku",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Kiku",
            path: "Sources/Kiku",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
