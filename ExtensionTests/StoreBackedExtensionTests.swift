@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

@Suite("Store-backed extension")
struct StoreBackedExtensionTests {
  @Test func rootItemUsesTheDomainDisplayName() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let item = try await fixture.lookup(.rootContainer)

    #expect(item.itemIdentifier == .rootContainer)
    #expect(item.filename == fixture.domain.displayName)
    #expect(item.contentType == .folder)
  }

  @Test func itemLookupReadsASingleRow() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let item = try await fixture.lookup(NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))

    #expect(item.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(item.filename == "budget.csv")
    #expect(item.parentItemIdentifier.rawValue == fixture.folderIdentifier.hex)
    #expect(item.documentSize == 76)
    let version = try #require(item.itemVersion)
    #expect(version.contentVersion == Data("000000000000c100".utf8))
    #expect(version.metadataVersion == ItemPresentation.present(fixture.file).metadataVersion)
  }

  @Test func folderPagesStartAtEitherInitialPage() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let byName = try fixture.list(
      container: .rootContainer,
      startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
    )
    let byDate = try fixture.list(
      container: .rootContainer,
      startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByDate as Data)
    )

    #expect(Array(byName.items.prefix(2)) == Array(byDate.items.prefix(2)))
    #expect(byName.items == fixture.rootNames.sorted())
  }

  @Test func workingSetListsEveryItemAndReportsTheAnchor() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let listed = try fixture.list(
      container: .workingSet,
      startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByDate as Data),
      pageSize: 3
    )
    #expect(listed.items.count == (try fixture.reader.itemCount()))
    #expect(listed.items.sorted() == fixture.allNames.sorted())

    let anchor = try await fixture.syncAnchor(container: .workingSet)
    #expect(anchor.rawValue == (try fixture.reader.anchor()).data)
  }

  @Test func folderPagesUseTheSortKeyAndIdentifierAsTheToken() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let listed = try fixture.list(
      container: .rootContainer,
      startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data),
      pageSize: 1
    )

    #expect(listed.items == fixture.rootNames.sorted())
    #expect(listed.pages == fixture.rootNames.count)
  }

  @Test func aMissingFolderRowIsRefused() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let missing = NSFileProviderItemIdentifier(ItemIdentifier(rawValue: 0xFFFF).hex)
    do {
      _ = try fixture.enumerator(for: missing)
      Issue.record("a missing folder was listed instead of refused")
    } catch {
      let providerError = try #require(error as? NSFileProviderError)
      #expect(providerError.code == .noSuchItem)
    }
  }

  @Test func anUnreadableStoreIsRetryable() throws {
    let directory = try makeExtensionTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let variant = Variant(
      appBundleID: "dev.ranokay.kumo.dev",
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: directory
    )
    let domainIdentifier = UUID().uuidString
    try FileManager.default.createDirectory(
      at: variant.itemStoreURL, withIntermediateDirectories: true)
    try Data("not a SQLite database".utf8)
      .write(to: variant.storeURL(forDomain: domainIdentifier))
    let domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(domainIdentifier),
      displayName: "kumo@example.com"
    )
    let provider = KumoFileProviderExtension(domain: domain, variant: variant)

    do {
      _ = try provider.enumerator(for: .rootContainer, request: NSFileProviderRequest())
      Issue.record("an unreadable store was listed instead of failing")
    } catch {
      let providerError = try #require(error as? NSFileProviderError)
      #expect(providerError.code == .serverUnreachable)
    }
  }

  @Test func theUnservedTrashStaysEmpty() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .trashContainer)
    #expect(enumerator is EmptyEnumerator)
  }

  @Test func changesFromTheCurrentEpochFinishWithoutChanges() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .workingSet)
    let current = try fixture.reader.anchor()
    let recorder = ChangeRecorder()

    enumerator.enumerateChanges?(
      for: recorder,
      from: NSFileProviderSyncAnchor(current.data)
    )

    #expect(recorder.error == nil)
    #expect(recorder.anchor?.rawValue == current.data)
    #expect(recorder.moreComing == false)
  }

  @Test func changesFromAnotherEpochExpire() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .workingSet)
    let current = try fixture.reader.anchor()
    let expired = ItemStoreAnchor(epoch: current.epoch &+ 1, sequence: current.sequence)
    let recorder = ChangeRecorder()

    enumerator.enumerateChanges?(
      for: recorder,
      from: NSFileProviderSyncAnchor(expired.data)
    )

    let error = try #require(recorder.error as? NSFileProviderError)
    #expect(error.code == .syncAnchorExpired)
  }

  @Test func aMissingItemIsRefused() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    do {
      _ = try await fixture.lookup(
        NSFileProviderItemIdentifier(ItemIdentifier(rawValue: 0xFFFF).hex))
      Issue.record("an unknown item was returned")
    } catch {
      let providerError = try #require(error as? NSFileProviderError)
      #expect(providerError.code == .noSuchItem)
    }
  }
}

private struct ExtensionFixture {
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

private final class EnumerationRecorder: NSObject, NSFileProviderEnumerationObserver {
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

private final class ChangeRecorder: NSObject, NSFileProviderChangeObserver {
  var anchor: NSFileProviderSyncAnchor?
  var moreComing = false
  var error: (any Error)?

  func didUpdate(_ updatedItems: [any NSFileProviderItem]) {
    // This change test only checks the anchor and errors.
  }

  func didDeleteItems(withIdentifiers deletedItemIdentifiers: [NSFileProviderItemIdentifier]) {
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

private func makeExtensionTemporaryDirectory() throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-extension-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

private func makeNode(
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
