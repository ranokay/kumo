@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// CONF-12: what the extension answers while a store is rebuilt and while the
/// system's disk import still holds identifiers from the store it replaced.
@Suite("Rebuild extension")
struct RebuildExtensionTests {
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

  @Test func aRebuildBlocksWrites() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let provider = fixture.extensionInstance()
    try RebuildMarker(
      storeURL: fixture.variant.storeURL(forDomain: fixture.domain.identifier.rawValue)
    ).set()

    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "new.txt",
      contentType: .plainText
    )
    let source = try fixture.stagedFile()
    let create = CreateCompletion()
    _ = provider.createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      create.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(create.wait())
    #expect((create.error as? NSFileProviderError)?.code == .serverUnreachable)

    let existing = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "budget.csv",
      contentType: .plainText
    )
    let baseVersion = NSFileProviderItemVersion(
      contentVersion: Data("000000000000c100".utf8), metadataVersion: Data("m".utf8))
    let rename = CreateCompletion()
    _ = provider.modifyItem(
      existing,
      baseVersion: baseVersion,
      changedFields: [.filename],
      contents: nil,
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      rename.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(rename.wait())
    #expect((rename.error as? NSFileProviderError)?.code == .serverUnreachable)

    let save = CreateCompletion()
    _ = provider.modifyItem(
      existing,
      baseVersion: baseVersion,
      changedFields: [.contents],
      contents: source,
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      save.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(save.wait())
    #expect((save.error as? NSFileProviderError)?.code == .serverUnreachable)
  }

  /// CONF-12: a read that fails is not a missing item. The store file can be
  /// gone between a rebuild's delete and its write, and `noSuchItem` there would
  /// make the system drop the local change.
  @Test func aReadThatFailsAnswersRetryably() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let provider = fixture.extensionInstance()
    try FileManager.default.removeItem(
      at: fixture.variant.storeURL(forDomain: fixture.domain.identifier.rawValue))
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "budget.csv",
      contentType: .plainText
    )
    let completion = CreateCompletion()

    _ = provider.modifyItem(
      item,
      baseVersion: NSFileProviderItemVersion(
        contentVersion: Data("000000000000c100".utf8), metadataVersion: Data("m".utf8)),
      changedFields: [],
      contents: nil,
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(completion.wait())
    #expect((completion.error as? NSFileProviderError)?.code == .serverUnreachable)
  }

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

}
