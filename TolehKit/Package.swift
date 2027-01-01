// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TolehKit",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "TolehKit", targets: ["TolehCore", "TolehMedia"])],
    targets: [
        // Pure logic: directions, camera paths, projects, the camera's own file format. No pictures.
        .target(name: "TolehCore"),
        // Pictures and sound: opening footage, drawing, playing, exporting, following people.
        .target(name: "TolehMedia", dependencies: ["TolehCore"], resources: [.copy("Resources/Beats.mlmodelc"), .copy("Resources/Beats.txt"), .copy("Resources/Songs")]),
        // Makes camera files whose contents are known exactly, for the tests.
        .target(name: "TolehFakes", dependencies: ["TolehCore"], path: "Tests/TolehFakes"),
        .testTarget(name: "TolehCoreTests", dependencies: ["TolehCore", "TolehFakes"]),
        .testTarget(name: "TolehMediaTests", dependencies: ["TolehMedia", "TolehFakes"]),
    ],
    swiftLanguageModes: [.v5]
)
