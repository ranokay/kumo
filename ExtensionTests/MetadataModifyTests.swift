@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing
import UniformTypeIdentifiers

/// A change without content is either the system propagating local metadata
/// after an upload, which Kumo acknowledges from its row, or a rename or move,
/// which goes to the app and comes back as MEGA's row (ADR-0005, ADR-0012).
@Suite("Extension metadata changes")
struct MetadataModifyTests {
  @Test("UPLOAD-8: a metadata-only modify is acknowledged without an upload")
  func aMetadataOnlyModifyIsAcknowledged() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "budget.csv",
      contentType: .commaSeparatedText
    )
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().modifyItem(
      item,
      baseVersion: NSFileProviderItemVersion(
        contentVersion: Data("000000000000c100".utf8),
        metadataVersion: Data()
      ),
      changedFields: [.contentModificationDate],
      contents: nil,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(completion.wait())
    #expect(completion.error == nil)
    #expect(completion.item?.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(completion.shouldFetchContent == false)
  }

  @Test("MOVE-1: a rename without content is forwarded and answers MEGA's row")
  func aRenameIsForwarded() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "renamed.csv",
      contentType: .commaSeparatedText
    )
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().modifyItem(
      item,
      baseVersion: NSFileProviderItemVersion(
        contentVersion: Data("000000000000c100".utf8),
        metadataVersion: Data()
      ),
      changedFields: [.filename],
      contents: nil,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(completion.wait())
    #expect(completion.error == nil)
    #expect(completion.item?.filename == "renamed.csv")
    #expect(
      completion.item?.parentItemIdentifier.rawValue == fixture.folderIdentifier.hex)
    let request = try #require(app.modifyRequests.first)
    #expect(request.item == fixture.fileIdentifier.hex)
    #expect(request.parent == fixture.folderIdentifier.hex)
    #expect(request.name == "renamed.csv")
  }

  @Test("MOVE-2: a move to the Trash sends the Trash container and answers a trashed row")
  func aMoveToTheTrashIsForwarded() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: .trashContainer,
      filename: "budget.csv",
      contentType: .commaSeparatedText
    )
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().modifyItem(
      item,
      baseVersion: NSFileProviderItemVersion(
        contentVersion: Data("000000000000c100".utf8),
        metadataVersion: Data()
      ),
      changedFields: [.parentItemIdentifier],
      contents: nil,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(completion.wait())
    #expect(completion.error == nil)
    #expect(completion.item?.parentItemIdentifier == .trashContainer)
    #expect(app.modifyRequests.first?.parent == FinderContainer.trashIdentifier)
  }

  @Test("MOVE-3: deleteItem is forwarded with the system's recursive option")
  func aDeleteIsForwarded() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }

    let error = await fixture.delete(NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))

    #expect(error == nil)
    let request = try #require(app.deleteRequests.first)
    #expect(request.item == fixture.fileIdentifier.hex)
    #expect(request.recursive)
  }

  @Test("CONF-7: a refused permanent delete carries the item the system restores")
  func aRejectedDeletionCarriesTheItem() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let row = SocketItem(
      identifier: fixture.fileIdentifier.hex,
      name: "budget.csv",
      kind: "file",
      handle: fixture.file.handle.hex,
      metadata: SocketItemMetadata(
        parent: nil,
        size: 76,
        creationDate: 1_800_000_000,
        modificationDate: 1_800_000_001,
        inTrash: true
      )
    )
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersDeletionRejectedItem: row)
    )
    defer { app.stop() }

    let error = await fixture.delete(NSFileProviderItemIdentifier(fixture.fileIdentifier.hex))
    let providerError = try #require(error as? NSError)
    #expect(providerError.domain == NSFileProviderErrorDomain)
    #expect(providerError.code == NSFileProviderError.deletionRejected.rawValue)
    // The header says this code is built with the item, and the system
    // re-creates the item from it.
    let carried = try #require(
      providerError.userInfo[NSFileProviderErrorItemKey] as? FileProviderItem)
    #expect(carried.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(carried.filename == "budget.csv")
    #expect(app.deleteRequests.first?.item == fixture.fileIdentifier.hex)
  }

  @Test("MOVE-3: a non-empty folder's refusal reaches Finder as directoryNotEmpty")
  func aDirectoryNotEmptyRefusalMaps() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersDeleteFailure: .directoryNotEmpty)
    )
    defer { app.stop() }

    let error = await fixture.delete(
      NSFileProviderItemIdentifier(fixture.folderIdentifier.hex))
    let providerError = try #require(error as? NSFileProviderError)
    #expect(providerError.code == .directoryNotEmpty)
  }
}
