@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// The extension's half of ADR-0018: a partial call forwards to the app and
/// hands the system the app's clone and range; a cancel and a failure answer
/// the codes the system expects.
@Suite("Extension partial contents")
struct PartialContentsTests {
  @Test("STREAM-1: a partial call forwards and answers the app's range")
  func forwardsAPartialCall() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      holds: false
    )
    defer { server.stop() }

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: NSFileProviderItemVersion(
        contentVersion: ItemPresentation.present(fixture.file).contentVersion,
        metadataVersion: ItemPresentation.present(fixture.file).metadataVersion
      ),
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 16384, length: 16384),
      aligningTo: 16384,
      options: []
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    #expect(expectation.error == nil)
    #expect(expectation.url?.lastPathComponent == staged.lastPathComponent)
    #expect(expectation.range == NSRange(location: 16384, length: 16384))
    #expect(expectation.item?.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    let request = try #require(server.partialRequests.first)
    #expect(server.partialRequests.count == 1)
    #expect(request.item == fixture.fileIdentifier.hex)
    #expect(request.offset == 16384)
    #expect(request.length == 16384)
    #expect(request.alignment == 16384)
  }

  @Test("STREAM-8: a partial answer presents the version the system asked for")
  func aPartialAnswerPresentsTheRequestedVersion() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      holds: false
    )
    defer { server.stop() }
    let presented = ItemPresentation.present(fixture.file)
    // A metadata version the row does not carry now: the answer must still
    // present the one the system asked for, or fileproviderd sees a change.
    let requested = NSFileProviderItemVersion(
      contentVersion: presented.contentVersion,
      metadataVersion: Data("an-older-metadata-version".utf8)
    )

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: requested,
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: []
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    #expect(expectation.error == nil)
    let item = try #require(expectation.item)
    let version = try #require(item.itemVersion)
    #expect(version == requested, "the answer presented another version")
    #expect(
      version.metadataVersion != presented.metadataVersion,
      "the test asked for the version the row already carries")
  }

  @Test("STREAM-8: strict versioning refuses a content version the store no longer holds")
  func aPartialAnswerRefusesAnotherVersion() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      holds: false
    )
    defer { server.stop() }
    let presented = ItemPresentation.present(fixture.file)
    let other = NSFileProviderItemVersion(
      contentVersion: Data("000000000000dead".utf8),
      metadataVersion: presented.metadataVersion
    )

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: other,
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: .strictVersioning
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.versionNoLongerAvailable.rawValue)
    #expect(server.partialRequests.isEmpty, "a refused version still reached the app")
  }

  @Test("STREAM-8: without strict versioning a partial answer serves the current version")
  func aPartialAnswerServesTheCurrentVersion() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      holds: false
    )
    defer { server.stop() }
    let presented = ItemPresentation.present(fixture.file)
    let other = NSFileProviderItemVersion(
      contentVersion: Data("000000000000dead".utf8),
      metadataVersion: Data("another-version".utf8)
    )

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: other,
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: []
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    #expect(expectation.error == nil, "a non-strict mismatch was refused")
    let item = try #require(expectation.item)
    let version = try #require(item.itemVersion)
    let current = NSFileProviderItemVersion(
      contentVersion: presented.contentVersion,
      metadataVersion: presented.metadataVersion
    )
    #expect(version == current, "the answer did not present the current version")
    #expect(server.partialRequests.count == 1)
  }

  @Test("STREAM-8: strict versioning refuses a node the app streamed instead")
  func strictVersioningRefusesAnotherNode() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: MegaHandle(rawValue: fixture.file.handle.rawValue + 1),
      holds: false
    )
    defer { server.stop() }
    let presented = ItemPresentation.present(fixture.file)
    let requested = NSFileProviderItemVersion(
      contentVersion: presented.contentVersion,
      metadataVersion: presented.metadataVersion
    )

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: requested,
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: .strictVersioning
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.versionNoLongerAvailable.rawValue)
    #expect(server.partialRequests.count == 1, "the app was not asked for the streamed node")
  }

  @Test("STREAM-1: a cancelled partial call ends with NSUserCancelledError and tells the app")
  func aCancelledPartialCallEndsCancelled() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      holds: true
    )
    defer { server.stop() }

    let expectation = PartialExpectation()
    let progress = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: NSFileProviderItemVersion(
        contentVersion: ItemPresentation.present(fixture.file).contentVersion,
        metadataVersion: ItemPresentation.present(fixture.file).metadataVersion
      ),
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: []
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(server.waitUntilHeld())
    progress.cancel()

    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.code == NSUserCancelledError)
    #expect(await poll { server.partialCancels == 1 })
  }

  @Test("STREAM-1: a row the store cannot see is retryable, not noSuchItem")
  func aMissingRowAnswersServerUnreachable() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier("ffff0000000000ff"),
      version: NSFileProviderItemVersion(
        contentVersion: Data("no-row".utf8),
        metadataVersion: Data("no-row".utf8)
      ),
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: .strictVersioning
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
  }

  @Test("STREAM-1: the app's failure answers serverUnreachable with Kumo's reason")
  func aFailedPartialCallAnswersServerUnreachable() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let server = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: staged,
      handle: fixture.file.handle,
      options: FakeExtensionOptions(answersFailure: true)
    )
    defer { server.stop() }

    let expectation = PartialExpectation()
    _ = fixture.extensionInstance().fetchPartialContents(
      for: NSFileProviderItemIdentifier(fixture.fileIdentifier.hex),
      version: NSFileProviderItemVersion(
        contentVersion: ItemPresentation.present(fixture.file).contentVersion,
        metadataVersion: ItemPresentation.present(fixture.file).metadataVersion
      ),
      request: NSFileProviderRequest(),
      minimalRange: NSRange(location: 0, length: 16384),
      aligningTo: 16384,
      options: .strictVersioning
    ) { url, item, range, flags, error in
      expectation.finish(url: url, item: item, range: range, flags: flags, error: error)
    }
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
    #expect(error.userInfo[NSLocalizedFailureReasonErrorKey] as? String == "no MEGA")
  }

  private func poll(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

/// The partial completion handler's values, boxed for the fetch's queue.
nonisolated final class PartialExpectation: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var storedURL: URL?
  private var storedItem: (any NSFileProviderItem)?
  private var storedRange = NSRange()
  private var storedError: (any Error)?

  var url: URL? {
    lock.lock()
    defer { lock.unlock() }
    return storedURL
  }

  var item: (any NSFileProviderItem)? {
    lock.lock()
    defer { lock.unlock() }
    return storedItem
  }

  var range: NSRange {
    lock.lock()
    defer { lock.unlock() }
    return storedRange
  }

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return storedError
  }

  func finish(
    url: URL?,
    item: (any NSFileProviderItem)?,
    range: NSRange,
    flags: NSFileProviderMaterializationFlags,
    error: (any Error)?
  ) {
    lock.lock()
    storedURL = url
    storedItem = item
    storedRange = range
    storedError = error
    lock.unlock()
    semaphore.signal()
  }

  func wait(timeout: TimeInterval = 40) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
  }
}
