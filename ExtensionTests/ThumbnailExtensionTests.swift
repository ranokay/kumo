@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// The extension's side of a `fetchThumbnails` call: what it forwards, what it
/// answers each item, and what a cancellation does.
@Suite("Extension thumbnails")
struct ThumbnailExtensionTests {
  @Test("THUMB-1, THUMB-4: a call's images reach their items, and one failure stays that item's")
  func imagesReachTheirItemsAndOneFailureStaysItsOwn() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let preview = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x41, 0x42, 0x00])
    let file = fixture.fileIdentifier.hex
    let photo = fixture.photoIdentifier.hex
    let folder = fixture.folderIdentifier.hex
    let missing = ItemIdentifier(rawValue: 0xFFFF_0000_0000_0001).hex
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(),
      thumbnails: .init(answers: [
        file: SocketThumbnail(item: file, data: preview, failure: nil),
        photo: SocketThumbnail(item: photo, data: nil, failure: "MEGA error -11: Access denied"),
      ])
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
    let recorder = ThumbnailRecorder()
    let end = ThumbnailCallExpectation()

    _ = provider.fetchThumbnails(
      for: [file, photo, folder, missing].map { NSFileProviderItemIdentifier($0) },
      requestedSize: CGSize(width: 2048, height: 2048),
      perThumbnailCompletionHandler: { identifier, data, error in
        recorder.record(identifier.rawValue, data: data, error: error)
      },
      completionHandler: { end.finish($0) }
    )

    #expect(end.wait())
    #expect(end.error == nil)
    let delivered = try #require(recorder.result(file))
    #expect(delivered.data == preview, "the item with an image did not receive MEGA's bytes")
    #expect(delivered.error == nil)
    let failed = try #require(recorder.result(photo))
    #expect(failed.data == nil)
    #expect((failed.error as? NSFileProviderError)?.code == .serverUnreachable)
    let refusedFolder = try #require(recorder.result(folder))
    #expect((refusedFolder.error as? NSFileProviderError)?.code == .noSuchItem)
    let refusedMissing = try #require(recorder.result(missing))
    #expect((refusedMissing.error as? NSFileProviderError)?.code == .noSuchItem)
    #expect(
      app.thumbnailRequests == [[file, photo]],
      "the call forwarded something other than its two files")
  }

  @Test("THUMB-1: a present no-image answer reaches File Provider without an error")
  func noImageReachesFileProviderWithoutAnError() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let item = fixture.photoIdentifier.hex
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(),
      thumbnails: .init(answers: [
        item: SocketThumbnail(item: item, data: nil, failure: nil)
      ])
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
    let recorder = ThumbnailRecorder()
    let end = ThumbnailCallExpectation()

    let progress = provider.fetchThumbnails(
      for: [NSFileProviderItemIdentifier(item)],
      requestedSize: CGSize(width: 2048, height: 2048),
      perThumbnailCompletionHandler: { identifier, data, error in
        recorder.record(identifier.rawValue, data: data, error: error)
      },
      completionHandler: { end.finish($0) }
    )

    #expect(end.wait())
    #expect(end.error == nil)
    #expect(progress.isFinished)
    let delivered = try #require(recorder.result(item))
    #expect(delivered.data == nil)
    #expect(delivered.error == nil, "MEGA's no-image answer became an error")
  }

  @Test("THUMB-1: an Account domain without its store answers retryable errors")
  func anAccountWithoutAStoreIsRetryable() throws {
    let directory = try makeExtensionTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let variant = Variant(
      appBundleID: "dev.ranokay.kumo.dev",
      appGroup: "2W2K6387KJ.group.dev.ranokay.kumo.dev",
      containerURL: directory
    )
    let domain = NSFileProviderDomain(
      identifier: NSFileProviderDomainIdentifier(UUID().uuidString),
      displayName: "kumo@example.com"
    )
    let provider = KumoFileProviderExtension(
      domain: domain,
      variant: variant,
      connection: AppConnection(
        variant: variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
    let recorder = ThumbnailRecorder()
    let end = ThumbnailCallExpectation()
    let item = NSFileProviderItemIdentifier(ItemIdentifier(rawValue: 0xFFFF_0000_0000_0008).hex)

    let progress = provider.fetchThumbnails(
      for: [item],
      requestedSize: CGSize(width: 2048, height: 2048),
      perThumbnailCompletionHandler: { identifier, data, error in
        recorder.record(identifier.rawValue, data: data, error: error)
      },
      completionHandler: { end.finish($0) }
    )

    #expect(end.wait())
    #expect(end.error == nil)
    #expect(progress.isFinished, "the answered call left its Progress unfinished")
    let delivered = try #require(recorder.result(item.rawValue))
    #expect(
      (delivered.error as? NSFileProviderError)?.code == .serverUnreachable,
      "a Drive whose store is missing was answered as a final no-image")
  }

  @Test("THUMB-1: an unreadable store is a retryable error, not noSuchItem")
  func anUnreadableStoreIsRetryable() throws {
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
    let provider = KumoFileProviderExtension(
      domain: domain,
      variant: variant,
      connection: AppConnection(
        variant: variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
    let recorder = ThumbnailRecorder()
    let end = ThumbnailCallExpectation()
    let item = NSFileProviderItemIdentifier(ItemIdentifier(rawValue: 0xFFFF_0000_0000_0009).hex)

    _ = provider.fetchThumbnails(
      for: [item],
      requestedSize: CGSize(width: 2048, height: 2048),
      perThumbnailCompletionHandler: { identifier, data, error in
        recorder.record(identifier.rawValue, data: data, error: error)
      },
      completionHandler: { end.finish($0) }
    )

    #expect(end.wait())
    #expect(end.error == nil)
    #expect(
      (recorder.result(item.rawValue)?.error as? NSFileProviderError)?.code == .serverUnreachable,
      "an unreadable store was answered as noSuchItem")
  }

  @Test("THUMB-3: cancelling ends the call with NSUserCancelledError and sends cancel")
  func cancellingEndsWithNSUserCancelledError() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let file = fixture.fileIdentifier.hex
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(),
      thumbnails: .init(holdsCall: true)
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: RefusingAppLauncher(),
        launchWait: 0.2
      )
    )
    let recorder = ThumbnailRecorder()
    let end = ThumbnailCallExpectation()

    // The extension answers the system first, then sends the cancel.
    let progress = provider.fetchThumbnails(
      for: [NSFileProviderItemIdentifier(file)],
      requestedSize: CGSize(width: 2048, height: 2048),
      perThumbnailCompletionHandler: { identifier, data, error in
        recorder.record(identifier.rawValue, data: data, error: error)
      },
      completionHandler: { end.finish($0) }
    )
    #expect(app.waitUntilHeld())
    progress.cancel()

    #expect(end.wait())
    let error = try #require(end.error as NSError?)
    #expect(error.domain == NSCocoaErrorDomain)
    #expect(error.code == NSUserCancelledError)
    #expect(await poll { app.thumbnailCancels == 1 }, "the app was not told to drop the fetch")
    #expect(recorder.recordedIdentifiers.isEmpty, "a cancelled call delivered a thumbnail")
  }

  private func poll(
    timeout: TimeInterval = 5,
    _ condition: () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }
}

private struct ThumbnailResult {
  let data: Data?
  let error: (any Error)?
}

private final class ThumbnailRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var results: [String: ThumbnailResult] = [:]

  func record(_ identifier: String, data: Data?, error: (any Error)?) {
    lock.lock()
    results[identifier] = ThumbnailResult(data: data, error: error)
    lock.unlock()
  }

  func result(_ identifier: String) -> ThumbnailResult? {
    lock.lock()
    defer { lock.unlock() }
    return results[identifier]
  }

  var recordedIdentifiers: [String] {
    lock.lock()
    defer { lock.unlock() }
    return Array(results.keys)
  }
}

private final class ThumbnailCallExpectation: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var storedError: (any Error)?
  private var answered = false

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return storedError
  }

  func finish(_ error: (any Error)?) {
    lock.lock()
    storedError = error
    answered = true
    lock.unlock()
    semaphore.signal()
  }

  func wait(timeout: TimeInterval = 10) -> Bool {
    semaphore.wait(timeout: .now() + timeout) == .success
  }
}
