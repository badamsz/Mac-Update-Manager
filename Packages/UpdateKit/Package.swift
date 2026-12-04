// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "UpdateKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UpdateKit", targets: ["UpdateKit"]),
        .executable(name: "mum", targets: ["mum"]),
    ],
    targets: [
        // Everything that is not UI: inventory, update sources, version
        // comparison and resolution. Builds and tests on Linux too, so the
        // matching rules can be tested without a Mac.
        .target(name: "UpdateKit"),
        // Command-line front end: `swift run mum check`.
        .executableTarget(name: "mum", dependencies: ["UpdateKit"]),
        .testTarget(
            name: "UpdateKitTests",
            dependencies: ["UpdateKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
