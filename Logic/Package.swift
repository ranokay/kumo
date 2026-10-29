// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "KumoLogic",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "KumoLogic", targets: ["KumoLogic"]),
    // Test data only. The app and the extensions link KumoLogic, never this.
    .library(name: "KumoMegaFake", targets: ["KumoMegaFake"]),
  ],
  targets: [
    .target(name: "KumoLogic", swiftSettings: [.swiftLanguageMode(.v6)]),
    .target(
      name: "KumoMegaFake",
      dependencies: ["KumoLogic"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .testTarget(
      name: "KumoLogicTests",
      dependencies: ["KumoLogic", "KumoMegaFake"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
