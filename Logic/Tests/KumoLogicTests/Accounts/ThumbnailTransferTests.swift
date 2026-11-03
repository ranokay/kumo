import Foundation
import Testing

@testable import KumoLogic

/// THUMB-5: thumbnails aren't transfers, so Pause can't hold one and the
/// Transfers list never shows one.
@Suite("Thumbnail transfers")
struct ThumbnailTransferTests {
  @Test("THUMB-5: a thumbnail request adds no pending work, so Pause can't hold it")
  func thumbnailsAddNoPendingWork() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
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
        send: ignoreProgress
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
    let record = try await signInFirstAccount(harness)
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
        send: ignoreProgress
      )
    }
    #expect(await harness.server.downloads.waitUntilStalled(video.handle))
    #expect(await harness.engine.pending.isIdle == false, "the download registered no work")

    let images = try await fetchThumbnails(harness, record, items: [csv], router: router)
    #expect(images[csv.identifier]?.failure == nil)

    _ = await router.handle(
      .cancelFetch(id: downloadID, domain: domain, item: video.identifier.hex),
      send: ignoreProgress
    )
    _ = await download.value
  }
}
