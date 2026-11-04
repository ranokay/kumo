import Foundation
import ImageIO
import KumoLogic

private let noFetchProgress: @Sendable (MegaFetchProgress) -> Void = { _ in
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
               kumo-mega version <keychain-service> <path> <local-file>
               kumo-mega rename <keychain-service> <path> <new-name>
               kumo-mega move <keychain-service> <path> <destination-folder-path>
               kumo-mega remove <keychain-service> <path>

        Write commands refuse any path outside /Kumo tests/.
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
      guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
      try await list(
        service: arguments[1],
        path: arguments[2],
        recursive: arguments.contains("--recursive")
      )
    case "versions":
      guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
      try await versions(service: arguments[1], path: arguments[2])
    case "sessions":
      try await sessions(service: arguments[1])
    case "images":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await images(service: arguments[1], path: arguments[2], to: arguments[3])
    case "rubbish":
      try await rubbish(service: arguments[1])
    case "download":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await download(service: arguments[1], path: arguments[2], to: arguments[3])
    default:
      throw KumoMegaCLIError.usage
    }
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
      try await version(service: arguments[1], path: arguments[2], file: arguments[3])
    case "rename":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await rename(service: arguments[1], path: arguments[2], name: arguments[3])
    case "move":
      guard arguments.count >= 4 else { throw KumoMegaCLIError.usage }
      try await move(service: arguments[1], path: arguments[2], to: arguments[3])
    case "remove":
      guard arguments.count >= 3 else { throw KumoMegaCLIError.usage }
      try await remove(service: arguments[1], path: arguments[2])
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
  /// name and parent and gives the content a new node handle.
  static func version(service: String, path: String, file: String) async throws {
    try requireTestPath(path)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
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

  static func remove(service: String, path: String) async throws {
    try requireTestPath(path)
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      try await mega.remove(node.handle)
      print("REMOVED \(hex(node.handle)) \(path)")
    }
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

extension KumoMegaCLI {
  static func describe(_ node: MegaNode) -> String {
    let parent = node.parent.map(hex) ?? "-"
    let kind = node.kind == .folder ? "folder" : "file"
    let fingerprint = node.fingerprint ?? "-"
    let size = node.size.map { String($0) } ?? "-"
    let modified = node.modificationDate.map { String(epoch($0)) } ?? "-"
    return """
      NODE handle=\(hex(node.handle)) parent=\(parent) kind=\(kind) size=\(size) \
      created=\(epoch(node.creationDate)) modified=\(modified) \
      fingerprint=\(fingerprint) name=\(node.name)
      """
  }

  /// Writes MEGA's thumbnail and preview for the file at `path` into
  /// `directory` and describes each: its format, pixel size and byte count. A
  /// file MEGA holds no image of that kind for prints `none`.
  static func images(service: String, path: String, to directory: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes { _ in }
      let node = try await resolve(path, in: mega)
      guard node.kind == .file else { throw KumoMegaCLIError.notAFile(path: path) }
      let folder = URL(fileURLWithPath: directory, isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      for kind in MegaImageKind.allCases {
        let url = folder.appendingPathComponent("\(node.name)-\(kind.rawValue)")
        do {
          try await mega.image(kind, of: node.handle, to: url)
          print("IMAGE kind=\(kind.rawValue) \(describeImage(url))")
        } catch MegaError.noImage {
          print("IMAGE kind=\(kind.rawValue) none")
        }
      }
    }
  }

  /// The format, pixel size and byte count of an image MEGA stores, read by
  /// ImageIO. MEGA pads its images, which ImageIO ignores.
  static func describeImage(_ url: URL) -> String {
    guard
      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
      let type = CGImageSourceGetType(source) as String?,
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else {
      return "unreadable"
    }
    let size =
      (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?
      .int64Value ?? 0
    return "format=\(type) width=\(width) height=\(height) bytes=\(size)"
  }

  /// The file's Version chain, current first: each older Version is a child of
  /// the next newer node (`docs/research/mega-node-handles.md`).
  static func versions(service: String, path: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let node = try await resolve(path, in: mega)
      guard node.kind == .file else { throw KumoMegaCLIError.notAFile(path: path) }
      for version in try await mega.versions(of: node.handle) {
        print("VERSION \(describe(version))")
      }
    }
  }

  /// The Rubbish Bin's root and its children, read-only. Live scenarios check
  /// there what Kumo trashed or deleted for good.
  static func rubbish(service: String) async throws {
    try await withSignedInAdapter(service: service) { mega, _ in
      try await mega.fetchNodes(progress: noFetchProgress)
      let bin = try await mega.rubbishNode()
      print("RUBBISH \(describe(bin))")
      try await printChildren(of: bin, in: mega, recursive: false)
    }
  }
}

do {
  try await KumoMegaCLI.run(Array(CommandLine.arguments.dropFirst()))
} catch {
  FileHandle.standardError.write(Data("kumo-mega: \(error)\n".utf8))
  exit(1)
}
