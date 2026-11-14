import Foundation
import KumoLogic

let noFetchProgress: @Sendable (MegaFetchProgress) -> Void = { _ in
  // The CLI prints the rows it needs after the fetch.
}

enum KumoMegaCLIError: Swift.Error, CustomStringConvertible {
  case usage
  case missing(component: String, path: String)
  case testsFolderRequired(path: String)
  case notAFolder(path: String)
  case notAFile(path: String)

  var description: String {
    switch self {
    case .usage:
      return """
        usage: kumo-mega list <keychain-service> <path> [--recursive]
               kumo-mega rubbish <keychain-service>
               kumo-mega versions <keychain-service> <path>
               kumo-mega sessions <keychain-service>
               kumo-mega images <keychain-service> <path> <destination-directory>
               kumo-mega download <keychain-service> <path> <destination>
               kumo-mega mkdir <keychain-service> <parent-path> <name>
               kumo-mega add <keychain-service> <parent-path> <local-file>
               kumo-mega version <keychain-service> <path> <local-file> [--rubbish --handle <hex>]
               kumo-mega rename <keychain-service> <path> <new-name>
               kumo-mega move <keychain-service> <path> <destination-folder-path>
               kumo-mega remove <keychain-service> <path> [--rubbish --handle <hex>]

        Write commands refuse any path outside /Kumo tests/. --rubbish names
        a trashed item by its name and handle, so a live run can only change
        the item it created; the Rubbish Bin may hold another of the same name.
        """
    case .missing(let component, let path):
      return "\(path) has no item named \(component)"
    case .testsFolderRequired(let path):
      return "\(path) is outside /Kumo tests/; write commands never touch the fixtures"
    case .notAFolder(let path):
      return "\(path) is not a folder"
    case .notAFile(let path):
      return "\(path) is not a file"
    }
  }
}

enum KumoMegaCLI {
  /// The CLI's write commands only run inside the SDK suite's run folders, so
  /// they can never change or delete the read-only fixtures.
  static let testsFolderName = "Kumo tests"

  static func run(_ arguments: [String]) async throws {
    guard let command = arguments.first, arguments.count >= 2 else {
      throw KumoMegaCLIError.usage
    }
    switch command {
    case "list", "versions", "sessions", "images", "download", "rubbish":
      try await readCommand(command, arguments)
    case "mkdir", "add":
      try await createCommand(command, arguments)
    case "version", "rename", "move", "remove":
      try await changeCommand(command, arguments)
    default:
      throw KumoMegaCLIError.usage
    }
  }

  private static func readCommand(_ command: String, _ arguments: [String]) async throws {
    switch command {
    case "list":
      try await listCommand(arguments)
    case "versions":
      try await versionsCommand(arguments)
    case "sessions":
      try await sessions(service: arguments[1])
    case "images":
      try await imagesCommand(arguments)
    case "download":
      try await downloadCommand(arguments)
    case "rubbish":
      try await rubbish(service: arguments[1])
    default:
      throw KumoMegaCLIError.usage
    }
  }

  private static func listCommand(_ arguments: [String]) async throws {
    guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
    try await list(
      service: arguments[1],
      path: arguments[2],
      recursive: arguments.contains("--recursive")
    )
  }

  private static func versionsCommand(_ arguments: [String]) async throws {
    guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
    try await versions(service: arguments[1], path: arguments[2])
  }

  private static func imagesCommand(_ arguments: [String]) async throws {
    guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
    try await images(service: arguments[1], path: arguments[2], to: arguments[3])
  }

  private static func downloadCommand(_ arguments: [String]) async throws {
    guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
    try await download(service: arguments[1], path: arguments[2], to: arguments[3])
  }

  private static func createCommand(_ command: String, _ arguments: [String]) async throws {
    switch command {
    case "mkdir":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await makeFolder(service: arguments[1], parent: arguments[2], name: arguments[3])
    case "add":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await add(service: arguments[1], parent: arguments[2], file: arguments[3])
    default:
      throw KumoMegaCLIError.usage
    }
  }

  private static func changeCommand(_ command: String, _ arguments: [String]) async throws {
    switch command {
    case "version":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await version(
        service: arguments[1], path: arguments[2], file: arguments[3],
        rubbish: arguments.contains("--rubbish"),
        handle: option("--handle", in: arguments))
    case "rename":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await rename(service: arguments[1], path: arguments[2], name: arguments[3])
    case "move":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await move(service: arguments[1], path: arguments[2], to: arguments[3])
    case "remove":
      guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
      try await remove(
        service: arguments[1], path: arguments[2],
        rubbish: arguments.contains("--rubbish"),
        handle: option("--handle", in: arguments))
    default:
      throw KumoMegaCLIError.usage
    }
  }

  static func list(service: String, path: String, recursive: Bool) async throws {
    try await withSignedInAdapter(service: service) { mega, account in
      print("ACCOUNT handle=\(hex(account.userHandle)) email=\(account.email)")
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      print(describe(node))
      if node.kind == .folder {
        try await printChildren(of: node, in: mega, recursive: recursive)
      }
    }
  }

  static func download(service: String, path: String, to destination: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      let url = URL(fileURLWithPath: destination)
      try await mega.download(node.handle, as: MegaDownloadToken(), to: url) { progress in
        if progress.transferred == progress.total || progress.transferred == 0 {
          print("DOWNLOAD transferred=\(progress.transferred) total=\(progress.total)")
        }
      }
      print(describe(node))
      print("DOWNLOADED \(url.path)")
    }
  }

  static func sessions(service: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      print("CLIENT userAgent=\(mega.clientUserAgent())")
      let sessions = try await mega.sessions()
      for session in sessions.sorted(by: { $0.creationDate < $1.creationDate }) {
        print(
          "SESSION current=\(session.isCurrent) alive=\(session.isAlive) created=\(epoch(session.creationDate)) userAgent=\(session.userAgent)"
        )
      }
    }
  }

  static func makeFolder(service: String, parent: String, name: String) async throws {
    try requireTestPath(parent)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let folder = try await resolveFolder(parent, in: mega)
      let created = try await mega.createFolder(named: name, in: folder.handle)
      print(describe(created))
    }
  }

  static func add(service: String, parent: String, file: String) async throws {
    try requireTestPath(parent)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let folder = try await resolveFolder(parent, in: mega)
      let url = URL(fileURLWithPath: file)
      let node = try await mega.uploadFile(
        at: url, named: url.lastPathComponent, in: folder.handle)
      print(describe(node))
    }
  }

  /// Uploads `file` as a new Version of the file at `path`: MEGA keeps the
  /// name and parent and gives the content a new node handle. With `rubbish`,
  /// `path` is a trashed file's name and `handle` must name it, so a live run
  /// only changes its own item.
  static func version(
    service: String,
    path: String,
    file: String,
    rubbish: Bool = false,
    handle: String? = nil
  ) async throws {
    if !rubbish {
      try requireTestPath(path)
    }
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node: MegaNode
      if rubbish {
        node = try await rubbishNode(
          named: path, handle: handle, kind: .file, in: mega)
      } else {
        node = try await resolve(path, in: mega)
      }
      guard node.kind == .file, let parent = node.parent else {
        throw KumoMegaCLIError.notAFile(path: path)
      }
      let url = URL(fileURLWithPath: file)
      let uploaded = try await mega.uploadFile(at: url, named: node.name, in: parent)
      print(describe(uploaded))
    }
  }

  static func rename(service: String, path: String, name: String) async throws {
    try requireTestPath(path)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      let renamed = try await mega.rename(node.handle, to: name)
      print(describe(renamed))
    }
  }

  static func move(service: String, path: String, to destination: String) async throws {
    try requireTestPath(path)
    try requireTestPath(destination)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      let folder = try await resolveFolder(destination, in: mega)
      let moved = try await mega.move(node.handle, to: folder.handle)
      print(describe(moved))
    }
  }

  /// Deletes an item for good. With `rubbish`, `path` is a trashed item's name
  /// and `handle` must name it, so a live run only deletes its own item.
  static func remove(
    service: String,
    path: String,
    rubbish: Bool = false,
    handle: String? = nil
  ) async throws {
    if !rubbish {
      try requireTestPath(path)
    }
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node: MegaNode
      if rubbish {
        node = try await rubbishNode(named: path, handle: handle, in: mega)
      } else {
        node = try await resolve(path, in: mega)
      }
      try await mega.remove(node.handle)
      print("REMOVED \(hex(node.handle)) \(path)")
    }
  }

  /// A trashed item, found by name and handle. The handle keeps a live run from
  /// changing an unrelated item that shares the name, which the bin allows.
  static func rubbishNode(
    named name: String,
    handle: String?,
    kind: MegaNodeKind? = nil,
    in mega: any MegaProtocol
  ) async throws -> MegaNode {
    guard let handle, let wanted = MegaHandle(hex: handle) else {
      throw KumoMegaCLIError.usage
    }
    let bin = try await mega.rubbishNode()
    let children = try await mega.children(of: bin.handle)
    guard let found = children.first(where: { $0.handle == wanted && $0.name == name }) else {
      throw KumoMegaCLIError.missing(component: name, path: "Rubbish Bin")
    }
    if let kind, found.kind != kind {
      throw KumoMegaCLIError.notAFile(path: name)
    }
    return found
  }

  /// The value following `--name`, when the caller passed one.
  static func option(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name),
      arguments.indices.contains(index + 1)
    else {
      return nil
    }
    return arguments[index + 1]
  }

  static func requireTestPath(_ path: String) throws {
    let components = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard components.count >= 2, components[0] == testsFolderName else {
      throw KumoMegaCLIError.testsFolderRequired(path: path)
    }
  }

  static func resolveFolder(_ path: String, in mega: any MegaProtocol) async throws
    -> MegaNode
  {
    let node = try await resolve(path, in: mega)
    guard node.kind == .folder else {
      throw KumoMegaCLIError.notAFolder(path: path)
    }
    return node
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

}

do {
  try await KumoMegaCLI.run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("kumo-mega: \(error)\n".utf8))
  exit(1)
}
