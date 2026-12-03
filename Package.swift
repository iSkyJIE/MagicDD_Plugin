// swift-tools-version:5.10
// MagicDD — 魔力 Gnoix plugin (Mori scraper engine, GPL-3.0-or-later).
// Pure-Swift core: platform detection, scrape-result parsing, filename
// sanitising, bundle version comparison. No network in this target.
// The Xcode plugin target compiles the same sources into one module.
import PackageDescription

let package = Package(
    name: "MagicDDCore",
    products: [
        .library(name: "MagicDDCore", targets: ["MagicDDCore"]),
    ],
    targets: [
        .target(
            name: "MagicDDCore",
            path: "Sources/MagicDDCore"
        ),
        .testTarget(
            name: "MagicDDCoreTests",
            dependencies: ["MagicDDCore"],
            path: "Tests/MagicDDCoreTests"
        ),
    ]
)
