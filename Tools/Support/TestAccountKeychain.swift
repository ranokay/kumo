import Foundation

/// Reads a test Account's email and password from the login keychain through
/// `/usr/bin/security`. The items were created by that tool, so it is trusted
/// to read them and no GUI keychain prompt appears.
enum TestAccountKeychain {
  struct Account: Sendable {
    let email: String
    let password: String
  }

  enum Failure: Swift.Error, CustomStringConvertible {
    case security(String)
    case missingEmail(String)
    case missingPassword(String)
    case invalidPasswordEncoding(String)

    var description: String {
      switch self {
      case .security(let message): return "security failed: \(message)"
      case .missingEmail(let service): return "keychain item \(service) has no email"
      case .missingPassword(let service): return "keychain item \(service) has no password"
      case .invalidPasswordEncoding(let service):
        return "keychain item \(service) has a password that is not UTF-8"
      }
    }
  }

  static func read(service: String) throws -> Account {
    let keychain = loginKeychain()
    let attributes = try security(["find-generic-password", "-s", service, keychain]).standardOutput
    guard let email = account(fromAttributes: attributes) else {
      throw Failure.missingEmail(service)
    }
    let password = try password(service: service, email: email, keychain: keychain)
    guard !password.isEmpty else {
      throw Failure.missingPassword(service)
    }
    return Account(email: email, password: password)
  }

  private static func account(fromAttributes text: String) -> String? {
    guard let start = text.range(of: "\"acct\"<blob>=\"") else {
      return nil
    }
    let rest = text[start.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else {
      return nil
    }
    return String(rest[..<end])
  }

  /// `security -w` hex-encodes a password with a non-printable byte, and
  /// `-g` shows that as `password: 0x…`. When `-g` shows a hex blob, decode it;
  /// otherwise `-w` prints the bytes unchanged.
  private static func password(service: String, email: String, keychain: String) throws -> String {
    let lookup = ["find-generic-password", "-s", service, "-a", email]
    let probe = try security(lookup + ["-g", keychain])
    if let hex = hexPassword(in: probe.standardError) ?? hexPassword(in: probe.standardOutput) {
      guard let data = data(fromHex: hex), let password = String(data: data, encoding: .utf8) else {
        throw Failure.invalidPasswordEncoding(service)
      }
      return password
    }
    var password = try security(lookup + ["-w", keychain]).standardOutput
    if password.hasSuffix("\n") {
      password.removeLast()
    }
    return password
  }

  private static func loginKeychain() -> String {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Keychains/login.keychain-db").path
  }

  private static func hexPassword(in text: String) -> String? {
    for line in text.split(separator: "\n") {
      let trimmed = line.drop(while: { $0 == " " })
      guard trimmed.hasPrefix("password: 0x") else {
        continue
      }
      let hex = trimmed.dropFirst("password: 0x".count).prefix(while: { $0.isHexDigit })
      return hex.isEmpty ? nil : String(hex)
    }
    return nil
  }

  private static func data(fromHex hex: String) -> Data? {
    guard hex.count % 2 == 0 else {
      return nil
    }
    var data = Data()
    data.reserveCapacity(hex.count / 2)
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else {
        return nil
      }
      data.append(byte)
      index = next
    }
    return data
  }

  private static func security(_ arguments: [String]) throws -> (
    standardOutput: String, standardError: String
  ) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = arguments
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let errorText = String(data: errorData, encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
      throw Failure.security(errorText.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return (String(data: data, encoding: .utf8) ?? "", errorText)
  }
}
