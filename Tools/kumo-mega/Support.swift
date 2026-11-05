import Foundation
import KumoLogic

extension KumoMegaCLI {
  /// Signs in as the keychain service's Account and always logs out, whether
  /// the body passed or threw, so the CLI leaves no Session behind.
  static func withSignedInAdapter<T>(
    service: String,
    _ body: (MegaSDKAdapter, MegaAccount) async throws -> T
  ) async throws -> T {
    let keychainAccount = try TestAccountKeychain.read(service: service)
    let cache = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-mega-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: cache)
    }

    let mega = MegaSDKAdapter(cacheDirectory: cache)
    do {
      let session = try await mega.signIn(
        email: keychainAccount.email,
        password: keychainAccount.password
      )
      let value = try await body(mega, session.account)
      try await mega.logout()
      return value
    } catch {
      try? await mega.logout()
      throw error
    }
  }

  static func hex(_ handle: MegaHandle) -> String {
    String(format: "0x%016llx", handle.rawValue)
  }

  static func epoch(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}
