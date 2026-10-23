// swift-tools-version: 6.2
import PackageDescription

// MEGA_SDK=cmake links the xcframeworks build-cmake.sh makes from the SDK's CMake and vcpkg build.
// Otherwise the SDK's own Swift package, with sdk-package.patch applied; fetch-sdk.sh sets it up.
let sdk = Context.environment["MEGA_SDK"] == "cmake" ? "megasdk-cmake" : "sdk"

let package = Package(
    name: "MegaSpike",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "vendor/\(sdk)")],
    targets: [
        .executableTarget(
            name: "MegaSpike",
            dependencies: [.product(name: "MEGASdk", package: sdk), "MegaApiShim"],
            // MEGASdk.h declares the HTTP server methods only under HAVE_LIBUV.
            swiftSettings: [.unsafeFlags(["-Xcc", "-DHAVE_LIBUV"])],
            // A sandboxed command-line tool needs an embedded Info.plist naming its bundle ID.
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                "-Xlinker", Context.packageDirectory + "/Info.plist",
            ])]
        ),
        // Reaches MegaApi calls the Objective-C wrapper leaves out.
        .target(
            name: "MegaApiShim",
            dependencies: [
                .product(name: "MEGASdk", package: sdk),
                .product(name: "MEGASdkCpp", package: sdk),
            ]
        ),
    ],
    cxxLanguageStandard: .cxx17
)
