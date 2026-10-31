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

  @Test func anInvalidPageTokenExpiresThePage() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .rootContainer)
    let recorder = EnumerationRecorder(pageSize: 2)
    enumerator.enumerateItems(
      for: recorder,
      startingAt: NSFileProviderPage(Data([1, 2, 3]))
    )

    let error = try #require(recorder.error as? NSFileProviderError)
    #expect(error.code == .pageExpired)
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

  @Test("FEED-6, FEED-7: the working set pages updates and deletions")
  func workingSetPagesUpdatesAndDeletions() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let start = try fixture.reader.anchor()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let removedRow = try #require(try fixture.reader.item(at: ["root-0"]))
    let renamed = copy(fixture.fileNode, name: "renamed.csv")
    let added = makeNode(
      0xD900, parent: fixture.folderNode.handle, name: "added.txt", kind: .file, size: 3)
    try fixture.writer.applyChanges(
      [
        MegaNodeChange(node: renamed, isRemoved: false),
        MegaNodeChange(node: added, isRemoved: false),
        MegaNodeChange(node: fixture.extraNodes[0], isRemoved: true),
      ],
      now: now
    )
    let current = try fixture.reader.anchor()

    let enumerator = try fixture.enumerator(for: .workingSet)
    var anchor = NSFileProviderSyncAnchor(start.data)
    var names: [String] = []
    var deleted: [String] = []
    var pages = 0
    var moreComing = true
    while moreComing {
      let recorder = ChangeRecorder(batchSize: 1)
      enumerator.enumerateChanges?(for: recorder, from: anchor)
      #expect(recorder.error == nil)
      names.append(contentsOf: recorder.updatedItems.map(\.filename))
      deleted.append(contentsOf: recorder.deleted.map(\.rawValue))
      #expect(recorder.updatedItems.count + recorder.deleted.count <= 1)
      anchor = try #require(recorder.anchor)
      moreComing = recorder.moreComing
      pages += 1
    }

    #expect(names.sorted() == ["added.txt", "renamed.csv"])
    #expect(deleted == [removedRow.identifier.hex])
    #expect(anchor.rawValue == current.data)
    #expect(pages == 3, "the journal did not page one change at a time")
  }

  @Test("FEED-7: a tombstone pruned after 30 days expires the anchor")
  func prunedTombstoneExpiresTheAnchor() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let start = try fixture.reader.anchor()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    try fixture.writer.applyChanges(
      [MegaNodeChange(node: fixture.extraNodes[1], isRemoved: true)],
      now: now
    )
    _ = try fixture.writer.pruneTombstones(
      now: now.addingTimeInterval(30 * 24 * 60 * 60 + 1))

    let enumerator = try fixture.enumerator(for: .workingSet)
    let recorder = ChangeRecorder()
    enumerator.enumerateChanges?(
      for: recorder,
      from: NSFileProviderSyncAnchor(start.data)
    )

    let error = try #require(recorder.error as? NSFileProviderError)
    #expect(error.code == .syncAnchorExpired)
  }

  @Test func folderEnumeratorsOnlyList() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .rootContainer)
    #expect(enumerator is StoreEnumerator)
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

  private func copy(_ node: MegaNode, name: String) -> MegaNode {
    MegaNode(
      handle: node.handle,
      parent: node.parent,
      name: name,
      kind: node.kind,
      size: node.size,
      creationDate: node.creationDate,
      modificationDate: node.modificationDate,
      fingerprint: node.fingerprint
    )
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
