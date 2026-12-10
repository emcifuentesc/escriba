// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EscribaCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EscribaCore", targets: ["EscribaCore"]),
    ],
    targets: [
        .target(name: "EscribaCore"),
        .testTarget(name: "EscribaCoreTests", dependencies: ["EscribaCore"]),
    ]
)
