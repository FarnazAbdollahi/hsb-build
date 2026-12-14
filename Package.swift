// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "HarkTube",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "HarkTube",
            path: "Sources/HarkTube"
        )
    ]
)
