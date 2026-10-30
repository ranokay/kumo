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
    // MEGA's .megaignore regex engine: std::regex behind a plain C interface.
    // Swift modules never enable C++ interoperability.
    .target(name: "KumoRegex"),
    // Debug builds carry Kumo Dev's debug socket protocol and switches. Release
    // builds compile them out, so the commands and socket name never ship.
    .target(
      name: "KumoLogic",
      dependencies: ["KumoRegex"],
      swiftSettings: [
        .swiftLanguageMode(.v6),
        .define("KUMO_DEBUG", .when(configuration: .debug)),
      ]
    ),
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
