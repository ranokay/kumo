@preconcurrency import FileProvider
// swiftlint:disable file_length
import Foundation
import KumoLogic
import Testing
import UniformTypeIdentifiers

/// UPLOAD-8, UPLOAD-11: the extension's half of a create and a saved edit. It
/// asks the app for the identifier, clones the system's content under that
/// identifier, forwards the upload and reports the app's answer (ADR-0002,
/// ADR-0012).
@Suite("Extension uploads")
struct UploadExtensionTests {  // swiftlint:disable:this type_body_length
  private let sourceContents = Data("the file the user saved".utf8)

  @Test("UPLOAD-8: createItem clones under the answered identifier and forwards it")
  func createItemClonesAndForwards() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let handle = MegaHandle(0xFFFF_0000_0000_0001)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: handle,
      holds: false
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "notes.txt")
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "notes.txt",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    let provider = fixture.extensionInstance()

    let progress = provider.createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(progress.totalUnitCount > 0 || progress.totalUnitCount == -1)
    #expect(completion.wait())
    #expect(completion.error == nil)

    let item = try #require(completion.item)
    #expect(item.itemIdentifier.rawValue == app.creationIdentifier.hex)
    #expect(item.filename == "notes.txt")
    #expect(item.parentItemIdentifier.rawValue == fixture.folderIdentifier.hex)
    let version = try #require(item.itemVersion)
    #expect(version.contentVersion == Data(handle.hex.utf8))

    let creation = try #require(app.creationRequests.first)
    #expect(creation.template == template.itemIdentifier.rawValue)
    #expect(creation.parent == fixture.folderIdentifier.hex)
    #expect(creation.name == "notes.txt")
    #expect(creation.kind == "file")

    let upload = try #require(app.uploadRequests.first)
    #expect(upload.item == app.creationIdentifier.hex)
    #expect(upload.template == template.itemIdentifier.rawValue)
    #expect(upload.parent == fixture.folderIdentifier.hex)
    #expect(upload.name == "notes.txt")
    #expect(upload.kind == "file")
    let staged = try #require(upload.path.map(URL.init(fileURLWithPath:)))
    #expect(staged.lastPathComponent == app.creationIdentifier.hex)
    #expect(
      staged.deletingLastPathComponent().lastPathComponent == fixture.domain.identifier.rawValue)
    #expect(try Data(contentsOf: staged) == sourceContents)
    #expect(completion.shouldFetchContent == false)
  }

  @Test("UPLOAD-11: a replayed create re-clones over the stale staged file")
  func replayedCreateReplacesTheStaleClone() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let staged = fixture.variant.uploadStagingURL
      .appendingPathComponent(fixture.domain.identifier.rawValue, isDirectory: true)
      .appendingPathComponent(app.creationIdentifier.hex)
    try FileManager.default.createDirectory(
      at: staged.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("a stale clone from before the crash".utf8).write(to: staged)
    let staleInode = try inode(of: staged)

    let source = try sourceFile(fixture, name: "notes.txt")
    let completion = createNewFile(fixture, named: "notes.txt", source: source)

    #expect(completion.wait())
    #expect(try Data(contentsOf: staged) == sourceContents)
    #expect(try inode(of: staged) != staleInode, "the stale clone was uploaded in place")
    #expect(app.uploadRequests.first?.path == staged.path)
  }

  @Test("CONF-12: a mayAlreadyExist create adopts the row the app answers")
  func mayAlreadyExistAdoptsTheRow() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: FakeExtensionOptions(
        reimportItem: SocketItem(fixture.file),
        reimportFetchesContent: true
      )
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "budget.csv")
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "budget.csv",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    let provider = fixture.extensionInstance()

    _ = provider.createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [.mayAlreadyExist],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(completion.wait())
    #expect(completion.error == nil)

    let item = try #require(completion.item)
    #expect(item.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(item.filename == "budget.csv")
    #expect(
      completion.shouldFetchContent,
      "the app's answer that the file is stale was dropped")
    let request = try #require(app.reimportRequests.first)
    #expect(request.parent == fixture.folderIdentifier.hex)
    #expect(request.name == "budget.csv")
    #expect(request.kind == "file")
    let clone = try #require(request.path.map(URL.init(fileURLWithPath:)))
    #expect(clone.lastPathComponent.hasSuffix(".reimport"))
    #expect(
      !FileManager.default.fileExists(atPath: clone.path),
      "the re-import's clone outlived its answer")
    #expect(app.creationRequests.isEmpty, "a matched item was created again")
    #expect(app.uploadRequests.isEmpty, "a matched item was uploaded again")
  }

  @Test("CONF-12: a mayAlreadyExist create with no row is created and uploaded")
  func mayAlreadyExistCreatesWhenNoRowMatches() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: MegaHandle(0xFFFF_0000_0000_0003),
      options: FakeExtensionOptions()
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "notes.txt")
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "notes.txt",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    let provider = fixture.extensionInstance()

    _ = provider.createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [.mayAlreadyExist],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(completion.wait())
    #expect(completion.error == nil)
    #expect(app.reimportRequests.count == 1)
    #expect(app.creationRequests.count == 1, "the item was not created")
    #expect(app.uploadRequests.count == 1, "the item was not uploaded")
    #expect(completion.item?.itemIdentifier.rawValue == app.creationIdentifier.hex)
    #expect(completion.shouldFetchContent == false)
  }

  @Test("CONF-12: a mayAlreadyExist create for a dataless file with no row is dropped")
  func mayAlreadyExistDropsADatalessOrphan() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: FakeExtensionOptions()
    )
    defer { app.stop() }
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier("__fp/fs/docID(198362)"),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "gone.txt",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    let provider = fixture.extensionInstance()

    _ = provider.createItem(
      basedOn: template,
      fields: [],
      contents: nil,
      options: [.mayAlreadyExist],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(completion.wait())
    let error = try #require(completion.error as? NSFileProviderError)
    // A dataless file with no cloud item has no bytes to keep, and answering
    // retryably would leave the system's disk import waiting forever.
    #expect(error.code == .noSuchItem)
    #expect(app.creationRequests.isEmpty)
    #expect(app.uploadRequests.isEmpty)
  }

  @Test("UPLOAD-11: modifyItem uploads the row's name and parent with no template")
  func modifyItemForwardsTheRow() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let handle = MegaHandle(0xFFFF_0000_0000_0002)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: handle,
      holds: false
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "budget.csv")
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "budget.csv",
      contentType: .commaSeparatedText
    )
    let completion = replaceContents(
      fixture, item, source: source, changedFields: [.contents])

    #expect(completion.wait())
    #expect(completion.error == nil)
    let completionItem = try #require(completion.item)
    #expect(completionItem.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    let version = try #require(completionItem.itemVersion)
    #expect(version.contentVersion == Data(handle.hex.utf8))

    #expect(app.creationRequests.isEmpty, "a saved edit began a creation")
    let upload = try #require(app.uploadRequests.first)
    #expect(upload.item == fixture.fileIdentifier.hex)
    #expect(upload.template == nil)
    #expect(upload.parent == fixture.folderIdentifier.hex)
    #expect(upload.name == "budget.csv")
    #expect(upload.targetParent == fixture.folderIdentifier.hex)
    #expect(upload.targetName == "budget.csv")
    #expect(upload.kind == "file")
    #expect(
      upload.version?.content == Data("000000000000c100".utf8),
      "the save did not carry Finder's base version")
    #expect(try Data(contentsOf: URL(fileURLWithPath: try #require(upload.path))) == sourceContents)
  }

  @Test("UPLOAD-11: a save with a rename uploads the row's target and reports the new name")
  func aSaveWithARenameForwardsBothNames() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "renamed.csv")
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "renamed.csv",
      contentType: .commaSeparatedText
    )
    let completion = replaceContents(
      fixture, item, source: source, changedFields: [.contents, .filename])
    #expect(completion.wait())
    #expect(completion.error == nil)
    let upload = try #require(app.uploadRequests.first)
    #expect(upload.name == "renamed.csv", "the call's rename did not reach the app")
    #expect(upload.parent == fixture.folderIdentifier.hex)
    #expect(upload.targetName == "budget.csv", "the content did not upload over the row")
    #expect(upload.targetParent == fixture.folderIdentifier.hex)
    #expect(completion.item?.filename == "renamed.csv")
  }

  @Test("UPLOAD-11: a plain save forwards the row's name, not a stale one")
  func aPlainSaveForwardsTheRowsName() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "stale.csv")
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "stale.csv",
      contentType: .commaSeparatedText
    )
    let completion = replaceContents(
      fixture, item, source: source, changedFields: [.contents])
    #expect(completion.wait())
    #expect(completion.error == nil)
    let upload = try #require(app.uploadRequests.first)
    #expect(upload.name == "budget.csv", "a stale Finder name reached the app")
    #expect(upload.renames == false)
    #expect(upload.moves == false)
    #expect(upload.targetName == "budget.csv")
  }

  @Test("UPLOAD-11: a save whose parent is the Trash forwards the Trash container")
  func aSaveInTheTrashForwardsTheContainer() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: false
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "budget.csv")
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier.trashContainer,
      filename: "budget.csv",
      contentType: .commaSeparatedText
    )
    let completion = replaceContents(
      fixture, item, source: source, changedFields: [.contents, .parentItemIdentifier])
    #expect(completion.wait())
    #expect(completion.error == nil)
    let upload = try #require(app.uploadRequests.first)
    #expect(upload.parent == FinderContainer.trashIdentifier)
    #expect(upload.moves == true)
    #expect(upload.renames == false)
    #expect(upload.targetParent == fixture.folderIdentifier.hex)
  }

  @Test("UPLOAD-18: an upload call whose app dies starts Kumo again")
  func anOpenUploadStartsKumoAgain() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(holdsUpload: true)
    )
    let launcher = RecordingAppLauncher()
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        clock: ManualKumoClock(),
        launchWait: 0.2
      )
    )
    let source = try sourceFile(fixture, name: "notes.txt")
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "notes.txt",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    _ = provider.createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    #expect(app.waitUntilHeld())
    app.stop()

    #expect(completion.wait(timeout: 20))
    let error = try #require(completion.error as? NSFileProviderError)
    #expect(error.code == .serverUnreachable)
    #expect(launcher.launchCount == 1, "the extension did not start Kumo for the open upload")
  }

  @Test("UPLOAD-8: the app's upload failure maps to its File Provider error")
  func anUploadFailureMapsToAFileProviderError() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersUploadFailure: .notAuthenticated)
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "notes.txt")
    let completion = createNewFile(fixture, named: "notes.txt", source: source)

    #expect(completion.wait())
    let error = try #require(completion.error as? NSFileProviderError)
    #expect(error.code == .notAuthenticated)
    // ADR-0012: the app's reason travels in the error's userInfo, which Finder
    // can show for the failed item.
    #expect(error.userInfo[NSLocalizedDescriptionKey] as? String == "fake app")
    #expect(error.userInfo[NSLocalizedFailureReasonErrorKey] as? String == "fake app")
  }

  @Test("TRANSFER-2: cannotSynchronize carries Kumo's reason")
  func cannotSynchronizeCarriesKumosReason() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersUploadFailure: .cannotSynchronize)
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "notes.txt")
    let completion = createNewFile(fixture, named: "notes.txt", source: source)

    #expect(completion.wait())
    let error = try #require(completion.error as? NSError)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.cannotSynchronize.rawValue)
    #expect(error.userInfo[NSLocalizedDescriptionKey] as? String == "fake app")
    #expect(error.userInfo[NSLocalizedFailureReasonErrorKey] as? String == "fake app")
  }

  @Test("UPLOAD-13: the call's progress follows the app's byte counts")
  func progressFollowsTheAppsByteCounts() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(holdsUpload: true)
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: "notes.txt")
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: "notes.txt",
      contentType: .plainText
    )
    let completion = CreateCompletion()
    let progress = fixture.extensionInstance().createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(app.waitUntilHeld())
    #expect(await poll { progress.completedUnitCount == 38 })
    app.release()
    #expect(completion.wait())
    #expect(progress.completedUnitCount == 76)
  }

  @Test("CONF-10: a collision answer becomes the system's collision error")
  func aCreateCollisionCarriesTheExistingItem() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let existing = collisionItem(fixture)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersCollision: existing)
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: existing.name)
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: existing.name,
      contentType: .plainText
    )
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }

    #expect(completion.wait())
    #expect(completion.item == nil)
    let error = try #require(completion.error as? NSFileProviderError)
    #expect(error.code == .filenameCollision)
    let nsError = try #require(completion.error as? NSError)
    let carried = try #require(
      nsError.userInfo[NSFileProviderErrorItemKey] as? any NSFileProviderItem)
    #expect(carried.itemIdentifier.rawValue == existing.identifier)
    #expect(carried.filename == existing.name)
  }

  @Test("CONF-14: a save's collision answer becomes the system's collision error")
  func aSaveCollisionCarriesTheExistingItem() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let existing = collisionItem(fixture)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersCollision: existing)
    )
    defer { app.stop() }
    let source = try sourceFile(fixture, name: existing.name)
    let item = TemplateItem(
      identifier: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: existing.name,
      contentType: .plainText
    )
    let completion = replaceContents(
      fixture, item, source: source, changedFields: [.contents, .filename])

    #expect(completion.wait())
    let error = try #require(completion.error as? NSFileProviderError)
    #expect(error.code == .filenameCollision)
    let nsError = try #require(completion.error as? NSError)
    let carried = try #require(
      nsError.userInfo[NSFileProviderErrorItemKey] as? any NSFileProviderItem)
    #expect(carried.itemIdentifier.rawValue == existing.identifier)
    #expect(carried.filename == existing.name)
  }

  private func collisionItem(_ fixture: ExtensionFixture) -> SocketItem {
    SocketItem(
      identifier: ItemIdentifier(rawValue: 0xFFFF_0000_0000_0300).hex,
      name: "notes.txt",
      kind: "file",
      handle: MegaHandle(0xFFFF_0000_0000_0301).hex,
      metadata: SocketItemMetadata(
        parent: fixture.folderIdentifier.hex,
        size: 76,
        creationDate: 1_800_000_000,
        modificationDate: 1_800_000_001
      )
    )
  }

  /// Creates `name` in the fixture's folder from `source`. The caller waits on the
  /// returned completion.
  private func createNewFile(
    _ fixture: ExtensionFixture,
    named name: String,
    source: URL
  ) -> CreateCompletion {
    let template = TemplateItem(
      identifier: NSFileProviderItemIdentifier(UUID().uuidString),
      parent: NSFileProviderItemIdentifier(fixture.folderIdentifier.hex),
      filename: name,
      contentType: .plainText
    )
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().createItem(
      basedOn: template,
      fields: [],
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    return completion
  }

  /// Replaces `item`'s contents from `source`, and its name or parent when
  /// `changedFields` says so. The caller waits on the returned completion.
  private func replaceContents(
    _ fixture: ExtensionFixture,
    _ item: TemplateItem,
    source: URL,
    changedFields: NSFileProviderItemFields
  ) -> CreateCompletion {
    let completion = CreateCompletion()
    _ = fixture.extensionInstance().modifyItem(
      item,
      baseVersion: NSFileProviderItemVersion(
        contentVersion: Data("000000000000c100".utf8),
        metadataVersion: Data()
      ),
      changedFields: changedFields,
      contents: source,
      options: [],
      request: NSFileProviderRequest()
    ) { item, fields, shouldFetchContent, error in
      completion.finish(
        item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    }
    return completion
  }

  private func sourceFile(_ fixture: ExtensionFixture, name: String) throws -> URL {
    let url = fixture.directory.appendingPathComponent("source-\(UUID().uuidString)-\(name)")
    try sourceContents.write(to: url)
    return url
  }

  private func inode(of url: URL) throws -> UInt64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return try #require((attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
  }

  private func poll(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}

/// A File Provider item as the system hands it to `createItem` and
/// `modifyItem`.
final class TemplateItem: NSObject, NSFileProviderItem {
  let itemIdentifier: NSFileProviderItemIdentifier
  let parentItemIdentifier: NSFileProviderItemIdentifier
  let filename: String
  let contentType: UTType
  let itemVersion: NSFileProviderItemVersion
  let capabilities: NSFileProviderItemCapabilities

  init(
    identifier: NSFileProviderItemIdentifier,
    parent: NSFileProviderItemIdentifier,
    filename: String,
    contentType: UTType
  ) {
    self.itemIdentifier = identifier
    self.parentItemIdentifier = parent
    self.filename = filename
    self.contentType = contentType
    self.itemVersion = NSFileProviderItemVersion(
      contentVersion: Data(),
      metadataVersion: Data()
    )
    self.capabilities =
      contentType == .folder ? [.allowsReading, .allowsContentEnumerating] : [.allowsReading]
  }
}

final class CreateCompletion: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private struct Result {
    var item: (any NSFileProviderItem)?
    var fields: NSFileProviderItemFields = []
    var shouldFetchContent = false
    var error: (any Error)?
  }

  private let lock = NSLock()
  private var result = Result()

  var item: (any NSFileProviderItem)? {
    lock.lock()
    defer { lock.unlock() }
    return result.item
  }

  var shouldFetchContent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return result.shouldFetchContent
  }

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return result.error
  }

  func finish(
    item: (any NSFileProviderItem)?,
    fields: NSFileProviderItemFields,
    shouldFetchContent: Bool,
    error: (any Error)?
  ) {
    lock.lock()
    result = Result(
      item: item, fields: fields, shouldFetchContent: shouldFetchContent, error: error)
    lock.unlock()
    semaphore.signal()
  }

  func wait(timeout: TimeInterval = 10) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
  }
}
