// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TuneBarCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "TuneBarCore", targets: ["TuneBarCore"])],
    targets: [
        .target(name: "TuneBarCore", path: "Sources", exclude: ["TuneBarApp.swift", "TuneBarMenu.swift", "OptionsPage.swift",
                         "Artwork.swift", "CompletionToast.swift", "AppleMusicCatalog.swift"],
                sources: ["Models.swift", "MusicBridge.swift", "MusicCatalog.swift", "AppleMusicCheck.swift", "TuneBarModel.swift"]),
        // Live checks of the real save path without the app's window.
        .executableTarget(name: "TuneBarProbe", dependencies: ["TuneBarCore"], path: "Tools/TuneBarProbe"),
        .testTarget(name: "TuneBarCoreTests", dependencies: ["TuneBarCore"], path: "Tests",
                    exclude: ["music-bridge.test.cjs"], sources: ["MonthNameTests.swift", "TuneBarModelTests.swift", "MusicCatalogTests.swift"])
    ]
)
