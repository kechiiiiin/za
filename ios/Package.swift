// swift-tools-version: 6.0
// 座 iPhone 版の「画面に依らない決まり」（App/Core）を Mac で直接テストする（make unit = swift test・シミュレータを起こさない）。
// アプリ（project.yml）も App/Core の同じファイルをそのままビルドする（写しを持たない）
import PackageDescription

let package = Package(
    name: "ZaPhoneCore",
    platforms: [.macOS(.v15), .iOS(.v18)],
    targets: [
        .target(name: "ZaPhone", path: "App/Core"),
        .testTarget(name: "ZaPhoneTests", dependencies: ["ZaPhone"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
