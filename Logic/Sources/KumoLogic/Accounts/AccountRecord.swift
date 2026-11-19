import Foundation

/// One Account Kumo knows: the MEGA user handle, the email shown on its Drive,
/// and the random identifier of the domain and of everything keyed by it.
public struct AccountRecord: Sendable, Equatable, Codable {
  public let userHandle: MegaHandle
  public let email: String
  public let domainIdentifier: String

  public init(userHandle: MegaHandle, email: String, domainIdentifier: String) {
    self.userHandle = userHandle
    self.email = email
    self.domainIdentifier = domainIdentifier
  }

  private enum CodingKeys: String, CodingKey {
    case userHandle
    case email
    case domainIdentifier
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let hex = try container.decode(String.self, forKey: .userHandle)
    guard let raw = UInt64(hex, radix: 16) else {
      throw DecodingError.dataCorruptedError(
        forKey: .userHandle,
        in: container,
        debugDescription: "a user handle is 16 hex characters"
      )
    }
    userHandle = MegaHandle(raw)
    email = try container.decode(String.self, forKey: .email)
    domainIdentifier = try container.decode(String.self, forKey: .domainIdentifier)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(userHandle.hex, forKey: .userHandle)
    try container.encode(email, forKey: .email)
    try container.encode(domainIdentifier, forKey: .domainIdentifier)
  }
}

/// The app's list of Accounts in the app group. The extension does not read it:
/// it opens a store from its domain identifier alone.
public struct AccountRegistry: Sendable {
  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public func load() throws -> [AccountRecord] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    let data = try Data(contentsOf: url)
    return try JSONDecoder().decode([AccountRecord].self, from: data)
  }

  public func save(_ records: [AccountRecord]) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(records)
    try data.write(to: url, options: .atomic)
  }

  public func add(_ record: AccountRecord) throws {
    var records = try load()
    records.removeAll { $0.userHandle == record.userHandle }
    records.append(record)
    try save(records)
  }

  public func remove(domainIdentifier: String) throws {
    var records = try load()
    let before = records.count
    records.removeAll { $0.domainIdentifier == domainIdentifier }
    guard records.count != before else { return }
    try save(records)
  }
}

/// What the app keeps for an Account instead of its password (ADR-0010).
public protocol SessionStore: Sendable {
  func save(token: String, for userHandle: MegaHandle) throws
  func token(for userHandle: MegaHandle) throws -> String?
  func delete(for userHandle: MegaHandle) throws
}

/// One Drive as the app sees it. `userEnabled` is the switch the user flips in
/// System Settings or Finder (ADR-0015), and `finderPath` is its folder in
/// `~/Library/CloudStorage/`.
public struct FileProviderDomainState: Sendable, Equatable {
  public let identifier: String
  public let displayName: String
  public let userEnabled: Bool
  public let finderPath: String?

  public init(
    identifier: String,
    displayName: String,
    userEnabled: Bool,
    finderPath: String?
  ) {
    self.identifier = identifier
    self.displayName = displayName
    self.userEnabled = userEnabled
    self.finderPath = finderPath
  }
}

/// The File Provider calls the engine makes. The app implements it with
/// `NSFileProviderManager`; logic tests record the calls.
public protocol FileProviderManaging: Sendable {
  func addDomain(identifier: String, displayName: String) async throws
  func domainIdentifiers() async throws -> [String]
  func domainStates() async throws -> [FileProviderDomainState]
  /// Waits for the system to catch up with the Drive and the provider. It never
  /// answers for a turned-off Drive, so `timeout` always applies.
  func waitForStabilization(identifier: String, timeout: TimeInterval) async throws
  /// The name the item has in the Drive's user-visible folder, from
  /// `NSFileProviderManager.getUserVisibleURL`. nil when the system has no URL
  /// for it yet, which is how a rename a completion returned is observed.
  func localName(driveIdentifier: String, itemIdentifier: String) async -> String?
  /// Asks the system to download the item, which makes it call `fetchContents`.
  func requestDownloadForItem(driveIdentifier: String, itemIdentifier: String) async
  /// Asks the system for one range of a partly streamed file, which lands the
  /// bytes a read-ahead fetched beyond the last range it returned. The system
  /// answers with `fetchPartialContents` for that range (ADR-0018).
  func requestDownloadForItem(
    driveIdentifier: String,
    itemIdentifier: String,
    offset: Int64,
    length: Int64
  ) async
  /// Clears `error` on every item a Drive failed with it (ADR-0012).
  func signalErrorResolved(driveIdentifier: String, error: FileProviderResolvedError) async
  /// Turns a downloaded item back into a Placeholder (Finder's Remove Download).
  func evictItem(driveIdentifier: String, itemIdentifier: String) async throws
  /// Asks fileproviderd to enumerate the Drive's working set again, which is
  /// how a change written to the store reaches Finder (ADR-0004). Returns
  /// false when the signal was not delivered.
  func signalWorkingSet(driveIdentifier: String) async -> Bool
  /// Asks the system to re-import every item on disk below the Drive root, after
  /// the store was rebuilt with new identifiers (ADR-0003, CONF-12). Its answer
  /// means the re-import began.
  func reimportItems(driveIdentifier: String) async throws
}

/// The errors `signalErrorResolved` can clear, as the app names them on a
/// Drive's manager.
public enum FileProviderResolvedError: Sendable, Hashable {
  case serverUnreachable
  /// Clears final upload errors on a Drive, which the Drive's Retry presses.
  case cannotSynchronize
  case notAuthenticated
  case insufficientQuota
}

/// Builds one MEGA client per Account. Its cache folder is keyed by the same
/// random domain identifier as the item store.
public protocol MegaFactory: Sendable {
  func makeMega(for domainIdentifier: String) -> any MegaProtocol
  /// Removes the SDK folder for a sign-in that never became an Account.
  func discardMega(for domainIdentifier: String)
}
