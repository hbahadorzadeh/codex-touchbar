// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Shepherd",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Shepherd", targets: ["Shepherd"])
    ],
    targets: [
        .executableTarget(name: "Shepherd", path: "Sources/CodexTouchBar")
    ]
)
