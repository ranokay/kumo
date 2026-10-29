import Foundation
import KumoLogic

enum KumoMegaCLIError: Swift.Error, CustomStringConvertible {
  case usage
  case missing(component: String, path: String)

  var description: String {
    switch self {
    case .usage:
      return """
        usage: kumo-mega list <keychain-service> <path> [--recursive]
               kumo-mega sessions <keychain-service> [--close-kumo-others]
        """
    case .missing(let component, let path):
      return "\(path) has no item named \(component)"
    }
  }
}

enum KumoMegaCLI {
  static func run(_ arguments: [String]) async throws {
    guard let command = arguments.first, arguments.count >= 2 else {
      throw KumoMegaCLIError.usage
    }
    switch command {
    case "list":
      guard arguments.count >= 3 else {
        throw KumoMegaCLIError.usage
      }
      try await list(
        service: arguments[1],
        path: arguments[2],
        recursive: arguments.contains("--recursive")
      )
    case "sessions":
      try await sessions(
        service: arguments[1],
        closeKumoOthers: arguments.contains("--close-kumo-others")
      )
    default:
      throw KumoMegaCLIError.usage
    }
  }

  static func list(service: String, path: String, recursive: Bool) async throws {
    try await withSignedInAdapter(service: service) { mega, account in
      print("ACCOUNT handle=\(hex(account.userHandle)) email=\(account.email)")
      try await mega.fetchNodes { _ in }
      let node = try await resolve(path, in: mega)
      print(describe(node))
      if node.kind == .folder {
        try await printChildren(of: node, in: mega, recursive: recursive)
      }
    }
  }

  static func sessions(service: String, closeKumoOthers: Bool) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      let sessions = try await mega.sessions()
      for session in sessions.sorted(by: { $0.creationDate < $1.creationDate }) {
        print(
          "SESSION current=\(session.isCurrent) alive=\(session.isAlive) created=\(epoch(session.creationDate)) userAgent=\(session.userAgent)"
        )
      }
      if closeKumoOthers {
        for session in sessions
        where session.isAlive && !session.isCurrent && session.userAgent.hasPrefix("Kumo/") {
          try await mega.killSession(session.handle)
          print(
            "CLOSED session created=\(epoch(session.creationDate)) userAgent=\(session.userAgent)")
        }
      }
    }
  }

  static func resolve(_ path: String, in mega: any MegaProtocol) async throws -> MegaNode {
    var node = try await mega.rootNode()
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      let children = try await mega.children(of: node.handle)
      guard let child = children.first(where: { $0.name == String(component) }) else {
        throw KumoMegaCLIError.missing(component: String(component), path: path)
      }
      node = child
    }
    return node
  }

  static func printChildren(
    of folder: MegaNode,
    in mega: any MegaProtocol,
    recursive: Bool
  ) async throws {
    let children = try await mega.children(of: folder.handle)
    for child in children.sorted(by: { $0.name < $1.name }) {
      print(describe(child))
      if recursive && child.kind == .folder {
        try await printChildren(of: child, in: mega, recursive: recursive)
      }
    }
  }

  static func describe(_ node: MegaNode) -> String {
    let parent = node.parent.map(hex) ?? "-"
    let kind = node.kind == .folder ? "folder" : "file"
    let fingerprint = node.fingerprint ?? "-"
    return """
      NODE handle=\(hex(node.handle)) parent=\(parent) kind=\(kind) size=\(node.size) \
      created=\(epoch(node.creationDate)) modified=\(epoch(node.modificationDate)) \
      fingerprint=\(fingerprint) name=\(node.name)
      """
  }

  /// Signs in as the keychain service's Account and always logs out, whether
  /// the body passed or threw, so the CLI leaves no Session behind.
  private static func withSignedInAdapter<T>(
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

  private static func hex(_ handle: MegaHandle) -> String {
    String(format: "0x%016llx", handle.rawValue)
  }

  private static func epoch(_ date: Date) -> Int64 {
    Int64(date.timeIntervalSince1970.rounded())
  }
}

do {
  try await KumoMegaCLI.run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("kumo-mega: \(error)\n".utf8))
  exit(1)
}
