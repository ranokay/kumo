import Foundation

/// The values that separate Kumo from Kumo Dev.
///
/// Every per-variant path derives from the app's bundle ID, the app group and
/// the app-group container. The app and the extension each read the app's
/// bundle ID from their own Info.plist, because the extension's bundle ID is
/// not the app's.
public struct Variant: Sendable, Equatable {
  public enum Field {
    public static let appBundleID = "KumoAppBundleID"
    public static let appGroup = "KumoAppGroup"
  }

  public enum LookupError: Error, Equatable {
    case missingInfoPlistValue(String)
    case missingAppGroupContainer(String)
  }

  public let appBundleID: String
  public let appGroup: String
  public let containerURL: URL

  public init(appBundleID: String, appGroup: String, containerURL: URL) {
    self.appBundleID = appBundleID
    self.appGroup = appGroup
    self.containerURL = containerURL
  }

  /// The Unix-domain socket both processes use. Its name is the same for both
  /// variants; the container it sits in is what differs.
  public var socketURL: URL {
    containerURL.appendingPathComponent("kumo.sock")
  }

  public var itemStoreURL: URL {
    containerURL.appendingPathComponent("ItemStore")
  }

  /// The app's download staging folder. A download writes
  /// `Downloads/<item identifier>`; the File Provider handoff clones land in
  /// `Downloads/Handoff/` (ADR-0002). The SDK's own cache stays in
  /// `MegaSDK/`, outside this folder, so a sweep here never touches it.
  public var downloadStagingURL: URL {
    containerURL.appendingPathComponent("Downloads", isDirectory: true)
  }

  /// The extension's upload staging folder. A `createItem` or `modifyItem`
  /// clones the system's source into `Uploads/<domain>/<item identifier>` and
  /// the app uploads that clone (ADR-0012).
  public var uploadStagingURL: URL {
    containerURL.appendingPathComponent("Uploads", isDirectory: true)
  }

  /// The app-group file that holds the last time an extension process started
  /// Kumo, so the once-a-minute limit survives extension restarts.
  public var appLaunchStampURL: URL {
    containerURL.appendingPathComponent("AppLaunch.json")
  }

  /// The store an Account's domain reads, keyed by its random domain identifier
  /// (ADR-0010). The extension finds it from `domain.identifier` alone.
  public func storeURL(forDomain identifier: String) -> URL {
    itemStoreURL.appendingPathComponent("\(identifier).sqlite")
  }

  /// Each Account's SDK client keeps its cache in its own folder, keyed the same
  /// way as its item store.
  public var megaSDKDirectoryURL: URL {
    containerURL.appendingPathComponent("MegaSDK")
  }

  public var accountRegistryURL: URL {
    containerURL.appendingPathComponent("Accounts.json")
  }

  /// Scratch space for the container check's read and write receipts.
  public var containerCheckURL: URL {
    containerURL.appendingPathComponent("ContainerCheck")
  }

  /// Each process's JSON Lines logs (ADR-0011).
  public var logsURL: URL {
    containerURL.appendingPathComponent("logs")
  }

  /// ADR-0010: the Session item's service is `<bundle-id>.session`, where the
  /// bundle ID is the app's.
  public var keychainService: String {
    "\(appBundleID).session"
  }

  /// Reads the app's bundle ID and app group from a process's Info.plist.
  public static func values(from bundle: Bundle) throws -> (appBundleID: String, appGroup: String) {
    guard let appBundleID = bundle.object(forInfoDictionaryKey: Field.appBundleID) as? String else {
      throw LookupError.missingInfoPlistValue(Field.appBundleID)
    }
    guard let appGroup = bundle.object(forInfoDictionaryKey: Field.appGroup) as? String else {
      throw LookupError.missingInfoPlistValue(Field.appGroup)
    }
    return (appBundleID, appGroup)
  }

  /// Resolves this process's variant. The container must come from the
  /// sandbox's app-group lookup: a sandboxed process's home is its own
  /// container, so a path built from `~` would be wrong.
  public static func current(bundle: Bundle = .main) throws -> Variant {
    let values = try values(from: bundle)
    guard
      let containerURL = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: values.appGroup
      )
    else {
      throw LookupError.missingAppGroupContainer(values.appGroup)
    }
    return Variant(
      appBundleID: values.appBundleID,
      appGroup: values.appGroup,
      containerURL: containerURL
    )
  }

  /// The subsystem both processes log under: the app's bundle ID.
  public static func logSubsystem(from bundle: Bundle = .main) -> String {
    if let values = try? values(from: bundle) {
      return values.appBundleID
    }
    return bundle.bundleIdentifier ?? "dev.ranokay.kumo"
  }
}
