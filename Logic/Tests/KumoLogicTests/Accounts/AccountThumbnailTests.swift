import Foundation
import KumoMegaFake
import Synchronization
import Testing

@testable import KumoLogic

/// THUMB-1 to THUMB-5 from `docs/testing.md`: which image a call returns, a
/// request that waits for the Account, cancellation, one file's failure, and
/// that thumbnails aren't transfers.
@Suite("Thumbnails")
struct AccountThumbnailTests {
  @Test("THUMB-1: MEGA's preview, its thumbnail when there is no preview, or none")
  func returnsPreviewThumbnailOrNone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let csv = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    let imageHandle = try #require(harness.fixture.imageFileHandle)

    let previews = try await fetch(harness, record, items: [video, csv])
    #expect(
      previews[video.identifier]?.data == harness.fixture.images[imageHandle]?.preview,
      "the call did not return MEGA's preview bytes as stored")
    #expect(previews[video.identifier]?.failure == nil)
    #expect(previews[csv.identifier]?.data == nil)
    #expect(
      previews[csv.identifier]?.failure == nil,
      "a file MEGA has no image for was answered as a failure")

    // The same file with its preview gone: Kumo answers the thumbnail instead.
    harness.server.setImages(
      MegaFileImages(preview: nil, thumbnail: MegaFixtures.MegaFixtureContent.thumbnail),
      for: imageHandle,
      email: harness.fixture.account.email
    )
    let thumbnails = try await fetch(harness, record, items: [video])
    #expect(thumbnails[video.identifier]?.data == MegaFixtures.MegaFixtureContent.thumbnail)
    #expect(thumbnails[video.identifier]?.failure == nil)
  }

  @Test("THUMB-2: a request waits until the app answers")
  func requestWaitsUntilTheAccountIsReady() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let imageHandle = try #require(harness.fixture.imageFileHandle)

    // A second engine over the same store: the app knows the Drive, but this
    // engine has not resumed, so its MEGA client and store are not ready.
    let waiting = AccountEngine(
      domainIdentifier: record.domainIdentifier,
      megaFactory: harness.factory,
      storeDirectory: harness.storeDirectory,
      downloadStagingDirectory: harness.downloadsBase,
      uploadStagingDirectory: harness.uploadsBase,
      registry: harness.registry,
      sessions: harness.sessions,
      fileProvider: harness.manager,
      clock: harness.clock
    )
    let router = ExtensionRequestRouter(engine: waiting, appDescription: "Kumo")
    let answer = Mutex<SocketAnswer?>(nil)
    let call = Task {
      let value = await router.handle(
        .fetchThumbnails(
          id: UUID(),
          domain: record.domainIdentifier,
          items: [video.identifier.hex]
        ),
        send: { _ in }
      )
      answer.withLock { $0 = value }
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(
      answer.withLock { $0 } == nil,
      "the request was answered before the Account was ready")

    try await waiting.resume(record)
    _ = await call.value
    guard case .thumbnails(_, let images) = answer.withLock({ $0 }) else {
      Issue.record("the waiting request did not answer with thumbnails")
      return
    }
    #expect(images.first?.data == harness.fixture.images[imageHandle]?.preview)
  }

  @Test("THUMB-3: a cancelled request ends cancelled and drops its fetch")
  func cancelEndsTheCallAndDropsItsFetch() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let handle = try #require(harness.fixture.imageFileHandle)
    harness.server.images.stall(handle, kind: .preview)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let domain = record.domainIdentifier
    let callID = UUID()

    let call = Task {
      await router.handle(
        .fetchThumbnails(id: callID, domain: domain, items: [video.identifier.hex]),
        send: { _ in }
      )
    }
    #expect(await harness.server.images.waitUntilStalled(handle, kind: .preview))
    #expect(
      await router.handle(
        .cancelThumbnails(id: callID, domain: domain), send: { _ in })
        == .cancelled(id: callID))
    #expect(await call.value == .cancelled(id: callID))
    #expect(
      harness.server.images.cancelledFetches == [handle],
      "the cancelled call left its image fetch running in the app")
  }

  @Test("THUMB-4: a failure for one file is answered for that file alone")
  func oneFilesFailureLeavesTheCallsOtherImages() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let csv = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    let email = harness.fixture.account.email
    let imageHandle = try #require(harness.fixture.imageFileHandle)

    // The video's fetch fails with something other than API_ENOENT, while the
    // CSV MEGA has an image for answers normally.
    harness.server.setImageError(
      .mega(code: -11, message: "Access denied"), for: imageHandle, email: email)
    harness.server.setImages(
      MegaFileImages(preview: MegaFixtures.MegaFixtureContent.preview, thumbnail: nil),
      for: harness.fixture.fileHandle,
      email: email
    )

    let images = try await fetch(harness, record, items: [video, csv])
    #expect(images[video.identifier]?.data == nil)
    #expect(images[video.identifier]?.failure != nil, "the failing file was answered as no image")
    #expect(images[csv.identifier]?.data == MegaFixtures.MegaFixtureContent.preview)
    #expect(images[csv.identifier]?.failure == nil)
  }

  @Test("THUMB-5: a thumbnail request adds no pending work, so Pause can't hold it")
  func thumbnailsAddNoPendingWork() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let handle = try #require(harness.fixture.imageFileHandle)
    harness.server.images.stall(handle, kind: .preview)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")

    let call = Task {
      await router.handle(
        .fetchThumbnails(
          id: UUID(),
          domain: record.domainIdentifier,
          items: [video.identifier.hex]
        ),
        send: { _ in }
      )
    }
    #expect(await harness.server.images.waitUntilStalled(handle, kind: .preview))
    #expect(
      await harness.engine.pending.isIdle,
      "the thumbnail request registered transfer work a Pause would hold")
    harness.server.images.resume(handle, kind: .preview)
    guard case .thumbnails(_, let images) = await call.value else {
      Issue.record("the stalled call did not answer with thumbnails")
      return
    }
    #expect(images.first?.data != nil)
    #expect(await harness.engine.pending.isIdle)
  }

  @Test("THUMB-5: a thumbnail request answers while a transfer holds pending work")
  func thumbnailsAnswerWhileATransferIsPending() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signIn(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let csv = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    let domain = record.domainIdentifier
    harness.server.downloads.stall(video.handle)
    let router = ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let downloadID = UUID()

    let download = Task {
      await router.handle(
        .fetchContents(id: downloadID, domain: domain, item: video.identifier.hex),
        send: { _ in }
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(video.handle))
    #expect(await harness.engine.pending.isIdle == false, "the download registered no work")

    let images = try await fetch(harness, record, items: [csv], router: router)
    #expect(images[csv.identifier]?.failure == nil)

    _ = await router.handle(
      .cancelFetch(id: downloadID, domain: domain, item: video.identifier.hex),
      send: { _ in }
    )
    _ = await download.value
  }

  private func signIn(_ harness: Harness) async throws -> AccountRecord {
    try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
  }

  private func fetch(
    _ harness: Harness,
    _ record: AccountRecord,
    items: [StoredItem],
    router: ExtensionRequestRouter? = nil
  ) async throws -> [ItemIdentifier: SocketThumbnail] {
    let router =
      router ?? ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
    let call = UUID()
    let answer = await router.handle(
      .fetchThumbnails(
        id: call,
        domain: record.domainIdentifier,
        items: items.map(\.identifier.hex)
      ),
      send: { _ in }
    )
    guard case .thumbnails(let answerID, let images) = answer else {
      Issue.record("the call did not answer with thumbnails: \(answer)")
      return [:]
    }
    #expect(answerID == call)
    var byItem: [ItemIdentifier: SocketThumbnail] = [:]
    for image in images {
      guard let item = ItemIdentifier(hex: image.item) else {
        Issue.record("the answer named an invalid item \(image.item)")
        continue
      }
      byItem[item] = image
    }
    return byItem
  }
}
