@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

struct ExtensionFixture {
  let directory: URL
  let variant: Variant
  let domain: NSFileProviderDomain
  let writer: ItemStoreWriter
  let reader: ItemStoreReader
  let root = MegaHandle(0xA100)
  let trashRoot = MegaHandle(0xA200)
  let folderNode: MegaNode
  let fileNode: MegaNode
  let photoNode: MegaNode
  let nestedNode: MegaNode
  let trashedNode: MegaNode
  let extraNodes: [MegaNode]
  let file: StoredItem
  let folderIdentifier: ItemIdentifier
  let fileIdentifier: ItemIdentifier
  let photoIdentifier: ItemIdentifier
  let trashedIdentifier: ItemIdentifier
  let rootNames: [String]
  let allNames: [String]

  /// The store and the rows a test reads, built from the same sample tree.
  private struct Contents {
    let writer: ItemStoreWriter
    let reader: ItemStoreReader
    let folder: MegaNode
    let fileNode: MegaNode
    let photo: MegaNode
    let nested: MegaNode
    let trashed: MegaNode
    let extras: [MegaNode]
    let file: StoredItem
    let folderIdentifier: ItemIdentifier
    let fileIdentifier: ItemIdentifier
    let photoIdentifier: ItemIdentifier
    let trashedIdentifier: ItemIdentifier
    let rootNames: [String]
    let allNames: [String]
  }

  init() throws {
    directory = try makeExtensionTemporaryDirectory()
    variant = Variant(
      appBundleID: "dev.ranokay.kumo.dev",
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: directory
    )
    let domainIdentifier = UUID().uuidString
    let contents = try Self.build(
      variant: variant,
      domainIdentifier: domainIdentifier,
      root: root,
      trashRoot: trashRoot
    )
    writer = contents.writer
    reader = contents.reader
    folderNode = contents.folder
    fileNode = contents.fileNode
    photoNode = contents.photo
    nestedNode = contents.nested
    trashedNode = contents.trashed
    extraNodes = contents.extras
    file = contents.file
    folderIdentifier = contents.folderIdentifier
    fileIdentifier = contents.fileIdentifier
    photoIdentifier = contents.photoIdentifier
    trashedIdentifier = contents.trashedIdentifier
    rootNames = contents.rootNames
    allNames = contents.allNames
    domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(domainIdentifier),
      displayName: "kumo@example.com"
    )
  }

  // The sample tree lists one node per case the extension tests read.
  // swiftlint:disable:next function_body_length
  private static func build(
    variant: Variant,
    domainIdentifier: String,
    root: MegaHandle,
    trashRoot: MegaHandle
  ) throws -> Contents {
    let folder = makeNode(0xB100, parent: root, name: "Documents", kind: .folder)
    let fileNode = makeNode(
      0xC100,
      parent: folder.handle,
      name: "budget.csv",
      kind: .file,
      size: 76,
      modified: 1_792_118_555,
      fingerprint: "DAUw3oQ-fDOaGB1LBGHD3fPK1QQbj9Fq"
    )
    let photoNode = makeNode(
      0xF100,
      parent: folder.handle,
      name: "photo.jpg",
      kind: .file,
      size: 2048,
      modified: 1_792_118_556
    )
    let extras = (0..<4).map { index in
      makeNode(UInt64(0xD100 + index), parent: root, name: "root-\(index)", kind: .folder)
    }
    let nested = makeNode(0xE100, parent: folder.handle, name: "Reports", kind: .folder)
    let trashed = makeNode(
      0xC200, parent: trashRoot, name: "trashed.txt", kind: .file, size: 5)

    let writer = try ItemStoreWriter(url: variant.storeURL(forDomain: domainIdentifier))
    try writer.writeFullDrive(
      root: root,
      trashRoot: trashRoot,
      items: [folder, fileNode, photoNode, nested] + extras + [trashed]
    )
    let reader = ItemStoreReader(url: variant.storeURL(forDomain: domainIdentifier))
    let top = try reader.page(parent: nil, after: nil, limit: 100)
    let folderRow = try #require(top.items.first { $0.name == "Documents" })
    let inside = try reader.page(parent: folderRow.identifier, after: nil, limit: 100)
    let fileRow = try #require(inside.items.first { $0.name == "budget.csv" })
    let photoRow = try #require(inside.items.first { $0.name == "photo.jpg" })
    let trashedRow = try #require(try reader.trashPage(after: nil, limit: 100).items.first)
    return Contents(
      writer: writer,
      reader: reader,
      folder: folder,
      fileNode: fileNode,
      photo: photoNode,
      nested: nested,
      trashed: trashed,
      extras: extras,
      file: fileRow,
      folderIdentifier: folderRow.identifier,
      fileIdentifier: fileRow.identifier,
      photoIdentifier: photoRow.identifier,
      trashedIdentifier: trashedRow.identifier,
      rootNames: top.items.map(\.name),
      allNames: try reader.allItems(after: nil, limit: 100).items.map(\.name)
    )
  }

  func extensionInstance() -> KumoFileProviderExtension {
    KumoFileProviderExtension(
      domain: domain,
      variant: variant,
      connection: AppConnection(
        variant: variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
  }

  func extensionInstance(connection: AppConnection?) -> KumoFileProviderExtension {
    KumoFileProviderExtension(domain: domain, variant: variant, connection: connection)
  }

  func lookup(_ identifier: NSFileProviderItemIdentifier) async throws -> any NSFileProviderItem {
    let provider = extensionInstance()
    return try await withCheckedThrowingContinuation { continuation in
      _ = provider.item(for: identifier, request: NSFileProviderRequest()) { item, error in
        if let error {
          continuation.resume(throwing: error)
        } else if let item {
          continuation.resume(returning: item)
        } else {
          continuation.resume(throwing: NSFileProviderError(.noSuchItem))
        }
      }
    }
  }

  /// The error `deleteItem` completes with, or nil when it accepts.
  func delete(_ identifier: NSFileProviderItemIdentifier) async -> (any Error)? {
    let provider = extensionInstance()
    let version = NSFileProviderItemVersion(contentVersion: Data(), metadataVersion: Data())
    return await withCheckedContinuation { continuation in
      _ = provider.deleteItem(
        identifier: identifier,
        baseVersion: version,
        options: [.recursive],
        request: NSFileProviderRequest()
      ) { error in
        continuation.resume(returning: error)
      }
    }
  }

  func enumerator(for container: NSFileProviderItemIdentifier) throws
    -> any NSFileProviderEnumerator
  {
    try extensionInstance().enumerator(
      for: container,
      request: NSFileProviderRequest()
    )
  }

  func list(
    container: NSFileProviderItemIdentifier,
    startingAt page: NSFileProviderPage,
    pageSize: Int = 500
  ) throws -> (items: [String], pages: Int) {
    let enumerator = try enumerator(for: container)
    var names: [String] = []
    var current: NSFileProviderPage? = page
    var pages = 0
    while let startingPage = current {
      let recorder = EnumerationRecorder(pageSize: pageSize)
      enumerator.enumerateItems(for: recorder, startingAt: startingPage)
      if let error = recorder.error { throw error }
      names.append(contentsOf: recorder.items.map(\.filename))
      current = recorder.nextPage
      pages += 1
    }
    return (names, pages)
  }

  func syncAnchor(container: NSFileProviderItemIdentifier) async throws
    -> NSFileProviderSyncAnchor
  {
    let enumerator = try enumerator(for: container)
    return try await withCheckedThrowingContinuation { continuation in
      enumerator.currentSyncAnchor? { anchor in
        if let anchor {
          continuation.resume(returning: anchor)
        } else {
          continuation.resume(throwing: NSFileProviderError(.serverUnreachable))
        }
      }
    }
  }

  func remove() {
    try? FileManager.default.removeItem(at: directory)
  }

  /// A file the fake app hands back, standing in for the app's staged download.
  func stagedFile() throws -> URL {
    let url = directory.appendingPathComponent("staged-\(UUID().uuidString)")
    try Data(repeating: 0x41, count: 76).write(to: url)
    return url
  }

}

final class EnumerationRecorder: NSObject, NSFileProviderEnumerationObserver {
  let pageSize: Int
  var items: [any NSFileProviderItem] = []
  var nextPage: NSFileProviderPage?
  var error: (any Error)?

  @objc var suggestedPageSize: Int {
    pageSize
  }

  init(pageSize: Int) {
    self.pageSize = pageSize
  }

  func didEnumerate(_ updatedItems: [any NSFileProviderItem]) {
    items.append(contentsOf: updatedItems)
  }

  func finishEnumerating(upTo nextPage: NSFileProviderPage?) {
    self.nextPage = nextPage
  }

  func finishEnumeratingWithError(_ error: any Error) {
    self.error = error
  }
}

final class ChangeRecorder: NSObject, NSFileProviderChangeObserver {
  let batchSize: Int
  var anchor: NSFileProviderSyncAnchor?
  var moreComing = false
  var error: (any Error)?
  var updatedItems: [any NSFileProviderItem] = []
  var deleted: [NSFileProviderItemIdentifier] = []

  @objc var suggestedBatchSize: Int {
    batchSize
  }

  init(batchSize: Int = 500) {
    self.batchSize = batchSize
  }

  func didUpdate(_ updatedItems: [any NSFileProviderItem]) {
    self.updatedItems.append(contentsOf: updatedItems)
  }

  func didDeleteItems(withIdentifiers identifiers: [NSFileProviderItemIdentifier]) {
    deleted.append(contentsOf: identifiers)
  }

  func finishEnumeratingChanges(
    upTo anchor: NSFileProviderSyncAnchor,
    moreComing: Bool
  ) {
    self.anchor = anchor
    self.moreComing = moreComing
  }

  func finishEnumeratingWithError(_ error: any Error) {
    self.error = error
  }
}

func makeExtensionTemporaryDirectory() throws -> URL {
  // AF_UNIX paths are limited to 104 bytes, and these tests put `kumo.sock`
  // inside this folder.
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("k-\(UUID().uuidString.prefix(8))", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

/// Records how many times the extension asked to start Kumo, and optionally
/// starts a fake app on the socket.
final class RecordingAppLauncher: AppLaunching, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  private let onLaunch: (@Sendable () -> Void)?

  init(onLaunch: (@Sendable () -> Void)? = nil) {
    self.onLaunch = onLaunch
  }

  var launchCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }

  func launchContainingApp(waitingUpTo _: TimeInterval) -> Bool {
    lock.lock()
    count += 1
    lock.unlock()
    onLaunch?()
    return true
  }
}

/// A launcher that never starts anything, for tests about a socket that stays
/// down.
struct RefusingAppLauncher: AppLaunching {
  func launchContainingApp(waitingUpTo _: TimeInterval) -> Bool {
    false
  }
}

func makeNode(
  _ handle: UInt64,
  parent: MegaHandle,
  name: String,
  kind: MegaNodeKind,
  size: Int64? = nil,
  modified: TimeInterval? = nil,
  fingerprint: String? = nil
) -> MegaNode {
  MegaNode(
    handle: MegaHandle(handle),
    parent: parent,
    name: name,
    kind: kind,
    size: kind == .file ? size : nil,
    creationDate: Date(timeIntervalSince1970: 1_792_118_600),
    modificationDate: kind == .file ? modified.map(Date.init(timeIntervalSince1970:)) : nil,
    fingerprint: kind == .file ? fingerprint : nil
  )
}
