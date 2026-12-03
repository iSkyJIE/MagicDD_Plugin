// swift-tools-version: 5.9
//  MagicDDCore only.
//
//  This package covers ONLY the pure-Swift core (Sources/MagicDDCore) and
//  its tests, so it can be built and tested on Linux / macOS without Xcode
//  and without the Gnoix host.
//
//  The full plugin target (Sources/MagicDDPlugin) imports GnoixPluginKit
//  and SwiftUI and is built with the Xcode project
//  (MagicDDPlugin.xcodeproj), linking GnoixPluginKit from a checked-out
//  Gnoix repo. It is deliberately NOT a SwiftPM target: GnoixPluginKit is
//  supplied by the host app, not by a package, and the host loads the
//  plugin as a dynamic framework, not as a package product.
import PackageDescription

let package = Package(
    name: "MagicDDCore",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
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
            path: "Tests/MagicDDCoreTests",
            resources: [
                .copy("Fixtures"),
            ]
        ),
    ]
)
