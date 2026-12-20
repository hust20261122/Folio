// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Folio",
    platforms: [.macOS("26.0")],
    targets: [
        // Library index: scanning, attribution, search, file watching. No UI.
        .target(name: "FolioCore"),
        // Rendering surface: WKWebView, local asset scheme, themes.
        .target(name: "FolioReader", dependencies: ["FolioCore"]),
        // The app.
        .executableTarget(name: "Folio", dependencies: ["FolioCore", "FolioReader"]),
        // Developer tool: headless checks, page snapshots and benchmarks.
        .executableTarget(name: "foliotool", dependencies: ["FolioCore", "FolioReader"]),
    ],
    swiftLanguageModes: [.v5]
)
