import Foundation
import Testing

@testable import KumoLogic

struct VariantTests {
  private let appID = "dev.ranokay.kumo"
  private let devID = "dev.ranokay.kumo.dev"
  private let appGroup = "2W2K6387KJ.group.dev.ranokay.kumo"

  @Test func pathsDeriveFromTheSuppliedContainer() {
    let container = URL(fileURLWithPath: "/tmp/one-container")
    let variant = Variant(appBundleID: appID, appGroup: appGroup, containerURL: container)

    #expect(variant.socketURL == container.appendingPathComponent("kumo.sock"))
    #expect(variant.itemStoreURL == container.appendingPathComponent("ItemStore"))
    #expect(variant.containerCheckURL == container.appendingPathComponent("ContainerCheck"))
    #expect(variant.keychainService == "dev.ranokay.kumo.session")
  }

  @Test func variantsDifferInEveryPerVariantPath() {
    let kumo = Variant(
      appBundleID: appID,
      appGroup: appGroup,
      containerURL: URL(fileURLWithPath: "/tmp/kumo")
    )
    let dev = Variant(
      appBundleID: devID,
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: URL(fileURLWithPath: "/tmp/kumo-dev")
    )

    #expect(kumo.socketURL != dev.socketURL)
    #expect(kumo.itemStoreURL != dev.itemStoreURL)
    #expect(kumo.keychainService != dev.keychainService)
    #expect(kumo.keychainService == "dev.ranokay.kumo.session")
    #expect(dev.keychainService == "dev.ranokay.kumo.dev.session")
  }

  @Test func keychainServiceFollowsTheAppBundleID() {
    let variant = Variant(
      appBundleID: devID,
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: URL(fileURLWithPath: "/tmp/kumo-dev")
    )

    #expect(variant.keychainService.hasPrefix(devID))
    #expect(variant.keychainService == "\(devID).session")
  }

  @Test func valuesComeFromTheBundleInfoPlist() throws {
    let bundleURL = try makeBundle(
      appBundleID: devID, appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev")
    defer { try? FileManager.default.removeItem(at: bundleURL) }
    let bundle = try #require(Bundle(url: bundleURL))

    let values = try Variant.values(from: bundle)

    #expect(values.appBundleID == devID)
    #expect(values.appGroup == "2W2K6387KJ.group.dev.ranokay.kumo.dev")
  }

  @Test func missingInfoPlistValueThrows() throws {
    let bundleURL = try makeBundle(appBundleID: nil, appGroup: "group")
    defer { try? FileManager.default.removeItem(at: bundleURL) }
    let bundle = try #require(Bundle(url: bundleURL))

    #expect(throws: Variant.LookupError.self) {
      try Variant.values(from: bundle)
    }
  }

  private func makeBundle(appBundleID: String?, appGroup: String) throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-variant-\(UUID().uuidString)", isDirectory: true)
    let contents = root.appendingPathComponent("Contents", isDirectory: true)
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var plist: [String: Any] = [Variant.Field.appGroup: appGroup]
    if let appBundleID {
      plist[Variant.Field.appBundleID] = appBundleID
    }
    let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
    return root
  }
}
