// swift-tools-version:5.10
import PackageDescription

// ロジック・サービス・SwiftUI画面をPackageに置き、macOS SDKでも型検査/テストできるようにしている。
// iOSアプリ本体(App/)は project.yml (XcodeGen) から本Packageを参照する薄いターゲット。
let package = Package(
    name: "PhotoSlim",
    defaultLocalization: "ja",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "PhotoSlimCore", targets: ["PhotoSlimCore"]),
        .library(name: "PhotoSlimUI", targets: ["PhotoSlimUI"]),
    ],
    targets: [
        .target(name: "PhotoSlimCore"),
        .target(name: "PhotoSlimUI", dependencies: ["PhotoSlimCore"],
                resources: [.process("Resources")]),
        .testTarget(name: "PhotoSlimCoreTests", dependencies: ["PhotoSlimCore"]),
        .testTarget(name: "PhotoSlimUITests", dependencies: ["PhotoSlimUI", "PhotoSlimCore"]),
    ]
)
