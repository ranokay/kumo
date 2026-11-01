@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing
import UniformTypeIdentifiers

/// A change without content is the system propagating local metadata after an
/// upload; Kumo acknowledges it without another upload. A rename still waits
/// for its own ticket.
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

  @Test("UPLOAD-8: a rename without content is still refused")
  func aRenameWithoutContentIsRefused() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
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
    let error = try #require(completion.error as? CocoaError)
    #expect(error.code == .featureUnsupported)
  }
}
