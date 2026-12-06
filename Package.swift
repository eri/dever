// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dever",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Local Intelligence: Gemma 4 E4B run on the Mac (docs/local-model-benchmark.md, section 9).
        // Pinned: a new runtime is a new behaviour, rerun the real-model tests before moving it.
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.32.3"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .executableTarget(
            name: "Dever",
            dependencies: [
                .product(name: "MLXLLM", package: "mlx-swift-lm"),
                .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
                .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"),
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Sources/Dever",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "DeverTests",
            dependencies: ["Dever"],
            path: "Tests/DeverTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
