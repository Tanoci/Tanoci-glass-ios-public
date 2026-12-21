// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TanosiIOS",
    platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "TanosiCore", targets: ["TanosiCore"])],
    targets: [
        .target(name: "TanosiCore"),
        .testTarget(name: "TanosiCoreTests", dependencies: ["TanosiCore"])
    ]
)
