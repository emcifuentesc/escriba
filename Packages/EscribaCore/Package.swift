// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EscribaCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EscribaCore", targets: ["EscribaCore"]),
    ],
    dependencies: [
        // Must match cohereMetalCommit in App/Resources/model-manifest.json (ADR 0001).
        .package(url: "https://github.com/BradleyFarquharson/cohere-metal", revision: "03ee5b8c0597c8bd414875944ddacbac96985d58"),
    ],
    targets: [
        .target(
            name: "EscribaCore",
            dependencies: [.product(name: "CohereMetal", package: "cohere-metal")]
        ),
        .testTarget(
            name: "EscribaCoreTests",
            dependencies: ["EscribaCore", .product(name: "CohereMetal", package: "cohere-metal")]
        ),
    ]
)
