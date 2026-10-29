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

    var description: String {
      switch self {
      case .security(let message): return "security failed: \(message)"
      case .missingEmail(let service): return "keychain item \(service) has no email"
      case .missingPassword(let service): return "keychain item \(service) has no password"
      }
    }
  }

  static func read(service: String) throws -> Account {
    let attributes = try security(["find-generic-password", "-s", service])
    guard let email = account(fromAttributes: attributes) else {
      throw Failure.missingEmail(service)
    }
    let password = try security(["find-generic-password", "-s", service, "-w"])
      .trimmingCharacters(in: .whitespacesAndNewlines)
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

  private static func security(_ arguments: [String]) throws -> String {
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
    guard process.terminationStatus == 0 else {
      let message = String(data: errorData, encoding: .utf8) ?? ""
      throw Failure.security(message.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return String(data: data, encoding: .utf8) ?? ""
  }
}
