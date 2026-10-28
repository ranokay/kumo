// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "KumoLogic",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "KumoLogic", targets: ["KumoLogic"])
  ],
  targets: [
    .target(name: "KumoLogic", swiftSettings: [.swiftLanguageMode(.v6)]),
    .testTarget(
      name: "KumoLogicTests",
      dependencies: ["KumoLogic"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
