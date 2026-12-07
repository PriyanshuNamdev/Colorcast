// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Colorcast",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Colorcast",
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
    ]
)
