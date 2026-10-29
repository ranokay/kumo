@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

struct ExtensionFixture {
  let directory: URL
  let variant: Variant
  let domain: NSFileProviderDomain
  let reader: ItemStoreReader
  let file: StoredItem
  let folderIdentifier: ItemIdentifier
  let fileIdentifier: ItemIdentifier
  let rootNames: [String]
  let allNames: [String]

  init() throws {
    directory = try makeExtensionTemporaryDirectory()
    variant = Variant(
      appBundleID: "dev.ranokay.kumo.dev",
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: directory
    )
    let domainIdentifier = UUID().uuidString
    let root = MegaHandle(0xA100)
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
    let extras = (0..<4).map { index in
      makeNode(
        UInt64(0xD100 + index),
        parent: root,
        name: "root-\(index)",
        kind: .folder
      )
    }
    let nested = makeNode(0xE100, parent: folder.handle, name: "Reports", kind: .folder)

    let writer = try ItemStoreWriter(url: variant.storeURL(forDomain: domainIdentifier))
    try writer.writeFullDrive(root: root, items: [folder, fileNode, nested] + extras)
    let reader = ItemStoreReader(url: variant.storeURL(forDomain: domainIdentifier))

    let top = try reader.page(parent: nil, after: nil, limit: 100)
    let folderRow = try #require(top.items.first { $0.name == "Documents" })
    let inside = try reader.page(parent: folderRow.identifier, after: nil, limit: 100)
    let fileRow = try #require(inside.items.first { $0.name == "budget.csv" })

    self.reader = reader
    file = fileRow
    folderIdentifier = folderRow.identifier
    fileIdentifier = fileRow.identifier
    rootNames = top.items.map(\.name)
    allNames = try reader.allItems(after: nil, limit: 100).items.map(\.name)
    domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(domainIdentifier),
      displayName: "kumo@example.com"
    )
  }

  func extensionInstance() -> KumoFileProviderExtension {
    KumoFileProviderExtension(domain: domain, variant: variant)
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
  var anchor: NSFileProviderSyncAnchor?
  var moreComing = false
  var error: (any Error)?

  func didUpdate(_: [any NSFileProviderItem]) {
    // This change test only checks the anchor and errors.
  }

  func didDeleteItems(withIdentifiers _: [NSFileProviderItemIdentifier]) {
    // This change test expects no deleted items.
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
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-extension-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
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
