// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DistillKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DistillCore", targets: ["DistillCore"]),
        .library(name: "DistillSpeech", targets: ["DistillSpeech"]),
        .library(name: "DistillSystem", targets: ["DistillSystem"]),
        .executable(name: "distill-transcribe", targets: ["distill-transcribe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "2.0.4"),
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1"),
    ],
    targets: [
        .target(
            name: "DistillCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")],
            resources: [.copy("Resources/prompts.json")]
        ),
        .target(
            name: "DistillSpeech",
            dependencies: [
                "DistillCore",
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
            ]
        ),
        .target(name: "DistillSystem", dependencies: ["DistillCore"]),
        .executableTarget(
            name: "distill-transcribe",
            dependencies: ["DistillSpeech", "DistillCore"]
        ),
        .testTarget(
            name: "DistillCoreTests", dependencies: ["DistillCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "DistillSystemTests", dependencies: ["DistillSystem", "DistillCore"]),
        .testTarget(name: "DistillSpeechTests", dependencies: ["DistillSpeech", "DistillCore"]),
    ]
)
