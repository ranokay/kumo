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

  /// BROWSE-4: a single item is looked up from the store.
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

  /// CONF-9: a package's copy moves a row onto a node of its own while Finder
  /// keeps the content version it holds. A fetch of that node must report the
  /// presented version, or the system sees a remote change it never had and
  /// fetches an unchanged file again.
  @Test("fetchContents reports the content version enumeration reports")
  func fetchContentsKeepsThePresentedContentVersion() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let copyNode = makeNode(
      0xC300, parent: fixture.folderNode.handle, name: "budget.csv", kind: .file,
      size: 76, modified: 1_792_118_555, fingerprint: fixture.fileNode.fingerprint)
    try fixture.writer.commitPackage(
      [
        PackageCopyRow(
          identifier: fixture.fileIdentifier, node: copyNode,
          parent: fixture.file.parent, keepsContentVersion: true)
      ],
      package: fixture.folderIdentifier,
      now: Date(timeIntervalSince1970: 1_800_000_000)
    )
    let row = try #require(try fixture.reader.item(fixture.fileIdentifier))
    #expect(row.handle == copyNode.handle, "the row did not move onto the copy")
    #expect(row.presentedContentVersion == fixture.file.handle)
    // Enumeration and item(for:) report the presented version.
    let lookedUp = try await fixture.lookup(
      NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))
    #expect(
      try #require(lookedUp.itemVersion).contentVersion
        == Data(fixture.file.handle.hex.utf8))

    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL, staged: staged, handle: row.handle,
      holds: false)
    defer { server.stop() }
    let provider = fixture.extensionInstance()
    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    let item = try #require(expectation.item)
    #expect(
      try #require(item.itemVersion).contentVersion
        == Data(fixture.file.handle.hex.utf8),
      "the fetch reported the copy's node as a new content version")

    // A row without a presented version reports the node the app downloaded.
    server.stop()
    let photo = try #require(try fixture.reader.item(fixture.photoIdentifier))
    #expect(photo.presentedContentVersion == nil)
    let secondStaged = try fixture.stagedFile()
    let secondServer = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL, staged: secondStaged, handle: photo.handle,
      holds: false)
    defer { secondServer.stop() }
    let (_, second) = startFetch(provider, item: fixture.photoIdentifier.hex)
    #expect(second.wait())
    let photoItem = try #require(second.item)
    #expect(try #require(photoItem.itemVersion).contentVersion == Data(photo.handle.hex.utf8))
  }

  private func startFetch(
    _ provider: KumoFileProviderExtension,
    item: String
  ) -> (Progress, FetchExpectation) {
    let expectation = FetchExpectation()
    let progress = provider.fetchContents(
      for: NSFileProviderItemIdentifier(item),
      version: nil,
      request: NSFileProviderRequest()
    ) { url, item, error in
      expectation.finish(url: url, item: item, error: error)
    }
    return (progress, expectation)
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

  /// BROWSE-4: the working set lists every item and reports the current anchor.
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

  /// BROWSE-4: a folder lists in pages.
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

  /// BROWSE-4: changes from another epoch expire.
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

extension StoreBackedExtensionTests {
  /// CONF-12: the system's disk import runs on after `reimportItems` answered
  /// (`NSFileProviderManager.h`: the completion comes when the import starts), so
  /// the extension still sees identifiers from the store the rebuild replaced.
  /// Every one of them answers retryably, because `noSuchItem` would make the
  /// system drop the file on disk, edits included.
  @Test func anIdentifierFromAnotherStoreAnswersRetryably() async throws {
    // A store written over a lost one: its identifiers are new, and the system
    // still holds the old ones.
    let fixture = try ExtensionFixture(rebuilt: true)
    defer { fixture.remove() }
    let provider = fixture.extensionInstance()
    // The rebuild marker is already clear: this is the import's own window.
    #expect(
      !RebuildMarker(
        storeURL: fixture.variant.storeURL(forDomain: fixture.domain.identifier.rawValue)
      )
      .isSet)
    let vanished = NSFileProviderItemIdentifier(ItemIdentifier.random().hex)

    do {
      _ = try await fixture.lookup(vanished)
      Issue.record("a lookup from the old store answered")
    } catch {
      #expect((error as? NSFileProviderError)?.code == .serverUnreachable)
    }

    let fetchError = await withCheckedContinuation { continuation in
      _ = provider.fetchContents(
        for: vanished,
        version: nil,
        request: NSFileProviderRequest()
      ) { _, _, error in
        continuation.resume(returning: error)
      }
    }
    #expect((fetchError as? NSFileProviderError)?.code == .serverUnreachable)

    do {
      _ = try provider.enumerator(for: vanished, request: NSFileProviderRequest())
      Issue.record("a folder from the old store was listed")
    } catch {
      #expect((error as? NSFileProviderError)?.code == .serverUnreachable)
    }

    let deleteError = await withCheckedContinuation { continuation in
      _ = provider.deleteItem(
        identifier: vanished,
        baseVersion: NSFileProviderItemVersion(
          contentVersion: Data(), metadataVersion: Data()),
        options: [],
        request: NSFileProviderRequest()
      ) { error in
        continuation.resume(returning: error)
      }
    }
    #expect((deleteError as? NSFileProviderError)?.code == .serverUnreachable)

    let thumbnailErrors = await withCheckedContinuation { continuation in
      _ = provider.fetchThumbnails(
        for: [vanished],
        requestedSize: CGSize(width: 2048, height: 2048),
        perThumbnailCompletionHandler: { _, _, error in
          continuation.resume(returning: error)
        },
        completionHandler: { _ in
          // The per-item answer carries the failure.
        }
      )
    }
    #expect((thumbnailErrors as? NSFileProviderError)?.code == .serverUnreachable)

    // A row this store minted and then deleted is still `noSuchItem`: the
    // system's delete and create retries depend on it (ADR-0005, CONF-7).
    let minted = ItemIdentifier.random()
    _ = try fixture.writer.beginUpload(
      identifier: minted,
      templateIdentifier: nil,
      parent: fixture.folderIdentifier,
      name: "gone.txt",
      kind: .file,
      now: Date()
    )
    _ = try fixture.writer.deleteItemRows(identifier: minted, now: Date())
    do {
      _ = try await fixture.lookup(NSFileProviderItemIdentifier(minted.hex))
      Issue.record("a deleted row from this store answered")
    } catch {
      #expect((error as? NSFileProviderError)?.code == .noSuchItem)
    }
  }

  /// CONF-12: while the Account's store is being rebuilt, no read may answer for
  /// the identifiers the system still holds from the old store.
  @Test func aRebuildingStoreAnswersRetryably() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let provider = fixture.extensionInstance()
    let providerMarker = RebuildMarker(
      storeURL: fixture.variant.storeURL(forDomain: fixture.domain.identifier.rawValue))
    try providerMarker.set()

    do {
      _ = try await fixture.lookup(NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))
      Issue.record("a rebuilding store answered a lookup")
    } catch {
      let providerError = try #require(error as? NSFileProviderError)
      #expect(providerError.code == .serverUnreachable)
    }
    do {
      _ = try provider.enumerator(
        for: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
        request: NSFileProviderRequest())
      Issue.record("a rebuilding store listed a folder")
    } catch {
      let providerError = try #require(error as? NSFileProviderError)
      #expect(providerError.code == .serverUnreachable)
    }
    let deleteError = await withCheckedContinuation { continuation in
      _ = provider.deleteItem(
        identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
        baseVersion: NSFileProviderItemVersion(
          contentVersion: Data("000000000000c100".utf8), metadataVersion: Data("m".utf8)),
        options: [],
        request: NSFileProviderRequest()
      ) { continuation.resume(returning: $0) }
    }
    #expect((deleteError as? NSFileProviderError)?.code == .serverUnreachable)

    providerMarker.clear()
    let item = try await fixture.lookup(NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))
    #expect(item.filename == "budget.csv")
  }

}
