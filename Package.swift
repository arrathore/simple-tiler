// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "simple-tiler",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "simple-tiler", targets: ["simple-tiler"])],
    targets: [.executableTarget(name: "simple-tiler")]
)
