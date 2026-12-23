// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "EscribaCore",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "EscribaCore", targets: ["EscribaCore"]),
    ],
    dependencies: [
        // Must match cohereMetalCommit in App/Resources/model-manifest*.json (ADR 0001).
        .package(url: "https://github.com/BradleyFarquharson/cohere-metal", revision: "6a63cfa0d53b4153ec0430e861e3fc058f007e48"),
        // Diarization only: the trait leaves out FluidAudio's TTS and text normalization. The release pins the
        // Hugging Face revision of its diarization models (see FluidAudioDiarizerTests).
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        .target(
            name: "EscribaCore",
            dependencies: [
                .product(name: "CohereMetal", package: "cohere-metal"),
                .product(name: "FluidAudio", package: "FluidAudio"),
            ]
        ),
        .testTarget(
            name: "EscribaCoreTests",
            dependencies: ["EscribaCore", .product(name: "CohereMetal", package: "cohere-metal")]
        ),
    ]
)
