import Foundation
import KumoLogic
import Security

/// The Session in the file-based login keychain (ADR-0010). Kumo never uses the
/// data protection keychain: apps signed without a provisioning profile cannot
/// (docs/research/signing.md). No password is ever written here.
nonisolated struct KeychainSessionStore: SessionStore {
  let service: String

  func save(token: String, for userHandle: MegaHandle) throws {
    try delete(for: userHandle)
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: userHandle.hex,
      kSecValueData: Data(token.utf8),
      // The file-based login keychain ignores this, but it records the intent
      // and keeps the item off other devices if macOS ever honours it.
      kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      kSecAttrSynchronizable: false,
    ]
    // NOSONAR: ADR-0010 keeps the Session readable by Kumo without an
    // authentication prompt; the login keychain's ACL still names this app.
    let status = SecItemAdd(query as CFDictionary, nil)  // NOSONAR
    guard status == errSecSuccess else {
      throw KeychainSessionError.status(status)
    }
  }

  func token(for userHandle: MegaHandle) throws -> String? {
    var query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: userHandle.hex,
      kSecMatchLimit: kSecMatchLimitOne,
    ]
    query[kSecReturnData] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound {
      return nil
    }
    guard status == errSecSuccess, let data = result as? Data,
      let token = String(data: data, encoding: .utf8)
    else {
      throw KeychainSessionError.status(status)
    }
    return token
  }

  func delete(for userHandle: MegaHandle) throws {
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: userHandle.hex,
    ]
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw KeychainSessionError.status(status)
    }
  }
}

enum KeychainSessionError: Error, CustomStringConvertible {
  case status(OSStatus)

  var description: String {
    switch self {
    case .status(let status):
      let message =
        (SecCopyErrorMessageString(status, nil) as String?) ?? "unknown keychain error"
      return "keychain \(status): \(message)"
    }
  }
}
