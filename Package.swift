// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PaperCore",
    // CLT 6.2 manifest API lacks .v26. App target is iOS 26; mark iOS-26-only APIs with @available(iOS 26, macOS 26, *).
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PaperModel", targets: ["PaperModel"]),
        .library(name: "ArxivImport", targets: ["ArxivImport"]),
        .library(name: "PDFImport", targets: ["PDFImport"]),
        .library(name: "SpeechScript", targets: ["SpeechScript"]),
        .library(name: "NeuralTTS", targets: ["NeuralTTS"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.7.0"),
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.4"),
    ],
    targets: [
        .target(name: "PaperModel"),
        .target(name: "ArxivImport", dependencies: ["PaperModel", "SwiftSoup"]),
        .target(name: "PDFImport", dependencies: ["PaperModel"]),
        .target(name: "SpeechScript", dependencies: ["PaperModel"]),
        .target(name: "NeuralTTS", dependencies: ["PaperModel", "FluidAudio"]),

        .testTarget(name: "ArxivImportTests", dependencies: ["ArxivImport"], resources: [.copy("Fixtures")]),
        .testTarget(name: "PDFImportTests", dependencies: ["PDFImport"]),
        .testTarget(name: "SpeechScriptTests", dependencies: ["SpeechScript"]),
        .testTarget(name: "NeuralTTSTests", dependencies: ["NeuralTTS"]),
    ]
)
