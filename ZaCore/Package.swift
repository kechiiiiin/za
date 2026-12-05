// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ZaCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "ZaCore", targets: ["ZaCore"])],
    targets: [
        .target(name: "ZaCore"),
        .testTarget(name: "ZaCoreTests", dependencies: ["ZaCore"]),
    ],
    swiftLanguageModes: [.v5]
)
