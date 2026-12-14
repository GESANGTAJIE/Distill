// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DistillKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DistillCore", targets: ["DistillCore"]),
        .library(name: "DistillSpeech", targets: ["DistillSpeech"]),
        .executable(name: "distill-transcribe", targets: ["distill-transcribe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/k2-fsa/sherpa-onnx", exact: "2.0.4"),
    ],
    targets: [
        .target(name: "DistillCore"),
        .target(
            name: "DistillSpeech",
            dependencies: [
                "DistillCore",
                .product(name: "sherpa-onnx", package: "sherpa-onnx"),
            ]
        ),
        .executableTarget(
            name: "distill-transcribe",
            dependencies: ["DistillSpeech", "DistillCore"]
        ),
        .testTarget(name: "DistillCoreTests", dependencies: ["DistillCore"]),
    ]
)
