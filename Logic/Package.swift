// swift-tools-version: 6.2
import PackageDescription

// A warning fails the build, as it does in the Xcode targets (Config/Base.xcconfig).
let strict: [SwiftSetting] = [.swiftLanguageMode(.v6), .treatAllWarnings(as: .error)]

let package = Package(
  name: "KumoLogic",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "KumoLogic", targets: ["KumoLogic"]),
    // The upload graphics processor (ADR-0019). The app, the CLI and the SDK
    // suite link it; the extension doesn't, so QuickLook stays out of the appex.
    .library(name: "KumoGfx", targets: ["KumoGfx"]),
    // Test data only. The app and the extensions link KumoLogic, never this.
    .library(name: "KumoMegaFake", targets: ["KumoMegaFake"]),
  ],
  targets: [
    // MEGA's .megaignore regex engine: std::regex behind a plain C interface.
    // Swift modules never enable C++ interoperability.
    .target(name: "KumoRegex", cxxSettings: [.treatAllWarnings(as: .error)]),
    // One QuickLook render per file, cut into MEGA's thumbnail and preview. It
    // has no SDK dependency, so the logic tests run it without MEGA.
    .target(
      name: "KumoGfx",
      swiftSettings: strict
    ),
    // Debug builds carry Kumo Dev's debug socket protocol and switches. Release
    // builds compile them out, so the commands and socket name never ship.
    .target(
      name: "KumoLogic",
      dependencies: ["KumoRegex"],
      swiftSettings: strict + [.define("KUMO_DEBUG", .when(configuration: .debug))]
    ),
    .target(
      name: "KumoMegaFake",
      dependencies: ["KumoLogic"],
      swiftSettings: strict
    ),
    .testTarget(
      name: "KumoLogicTests",
      dependencies: ["KumoLogic", "KumoGfx", "KumoMegaFake"],
      swiftSettings: strict
    ),
  ]
)
