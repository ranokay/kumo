import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// THUMB-1, THUMB-3 and THUMB-4 from `docs/testing.md`: which image a call
/// returns, a fetch the system cancels, and one file's failure.
@Suite("Thumbnails")
struct AccountThumbnailTests {
  @Test("THUMB-1: MEGA's preview, its thumbnail when there is no preview, or none")
  func returnsPreviewThumbnailOrNone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
    let video = try #require(
      try await harness.engine.readRow(at: "Videos/large-test-pattern.mp4"))
    let csv = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    let imageHandle = try #require(harness.fixture.imageFileHandle)

    let previews = try await fetchThumbnails(harness, record, items: [video, csv])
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
    let thumbnails = try await fetchThumbnails(harness, record, items: [video])
    #expect(thumbnails[video.identifier]?.data == MegaFixtures.MegaFixtureContent.thumbnail)
    #expect(thumbnails[video.identifier]?.failure == nil)
  }

  @Test("THUMB-3: a cancelled request ends cancelled and drops its fetch")
  func cancelEndsTheCallAndDropsItsFetch() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let record = try await signInFirstAccount(harness)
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
        send: ignoreProgress
      )
    }
    #expect(await harness.server.images.waitUntilStalled(handle, kind: .preview))
    #expect(
      await router.handle(
        .cancelThumbnails(id: callID, domain: domain), send: ignoreProgress)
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
    let record = try await signInFirstAccount(harness)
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

    let images = try await fetchThumbnails(harness, record, items: [video, csv])
    #expect(images[video.identifier]?.data == nil)
    #expect(images[video.identifier]?.failure != nil, "the failing file was answered as no image")
    #expect(images[csv.identifier]?.data == MegaFixtures.MegaFixtureContent.preview)
    #expect(images[csv.identifier]?.failure == nil)
  }
}
