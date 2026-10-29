import Foundation
import KumoLogic
import KumoMegaFake
import Testing

/// One test Account: the keychain item its password lives in and the fixture its
/// scenarios read.
struct TestAccount: Sendable, CustomTestStringConvertible {
  let keychainService: String
  let fixture: MegaFixture

  var testDescription: String {
    keychainService
  }

  static let all = [
    TestAccount(keychainService: "kumo-test-mega", fixture: MegaFixtures.firstAccount),
    TestAccount(keychainService: "kumo-test-mega-2", fixture: MegaFixtures.secondAccount),
  ]

  func credentials() throws -> MegaCredentials {
    let account = try TestAccountKeychain.read(service: keychainService)
    guard account.email == fixture.account.email else {
      throw TestAccountFailure.emailMismatch(
        service: keychainService,
        expected: fixture.account.email,
        actual: account.email
      )
    }
    return MegaCredentials(email: account.email, password: account.password)
  }
}

enum TestAccountFailure: Swift.Error, CustomStringConvertible {
  case emailMismatch(service: String, expected: String, actual: String)

  var description: String {
    switch self {
    case .emailMismatch(let service, let expected, let actual):
      return "keychain item \(service) is \(actual), but the fixture is \(expected)"
    }
  }
}

/// A scratch folder outside `~/Library/CloudStorage/` for the SDK's caches.
struct TemporaryDirectory {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("KumoSDKTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }

  /// A fresh cache folder for one adapter: the SDK names its SQLite cache after
  /// the session, so two clients must not share a base path.
  func makeCacheDirectory() throws -> URL {
    let cache = url.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    return cache
  }
}

extension MegaContractContext {
  /// The SDK side of the contract: a new adapter and cache for each client.
  static func sdk(
    account: TestAccount,
    credentials: MegaCredentials,
    directory: TemporaryDirectory
  ) -> MegaContractContext {
    MegaContractContext(
      fixture: account.fixture,
      credentials: credentials,
      makeMega: {
        MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())
      }
    )
  }
}
