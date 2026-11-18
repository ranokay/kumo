import CoreGraphics
import Foundation
import KumoGfx
import KumoLogic
import KumoMega
import Synchronization
import Testing
import UniformTypeIdentifiers

/// The deadline and concurrency scenarios: an upload whose render outlives the
/// deadline finishes without images, two Accounts render at once, and a client
/// released mid-render keeps its renderer alive (ADR-0019).
@Suite("SDK graphics processor concurrency", .serialized)
struct GfxSDKConcurrencyTests {
  @Test("GFX-3: an upload whose render passes the deadline finishes with neither image")
  func deadlineUploadsWithoutImages() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let staging = root.appendingPathComponent("Uploads", isDirectory: true)
    let hanging = HangForContentTypeRendering(hanging: try #require(UTType("com.nikon.raw-image")))
    let renderer = GfxRenderer(
      uploadStagingDirectory: staging,
      deadline: 0.2,
      rendering: hanging
    )

    try await withGfxRun(renderer: renderer, staging: staging) { run in
      let hung = try await run.upload("raw.nef")
      try await expectNoImages(run, of: hung)
      #expect(hanging.cancelCount == 1, "the deadline cancelled \(hanging.cancelCount) requests")

      // The same client still reaches the processor.
      let after = try await run.upload("photo.jpg")
      try await expectBothImages(run, of: after)
      print("GFX-3: the timed-out RAW uploaded without images, and the next upload got both")
    }
  }

  @Test("GFX-8: two Accounts render at once, each on its own processor")
  func twoAccountsRenderAtOnce() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let square = try makeTIFF(width: 12_000, height: 12_000, in: root)
    let barrier = RenderBarrier(accounts: ["first", "second"])
    let firstStaging = root.appendingPathComponent("First", isDirectory: true)
    let secondStaging = root.appendingPathComponent("Second", isDirectory: true)
    let firstRenderer = GfxRenderer(
      uploadStagingDirectory: firstStaging,
      deadline: 30,
      rendering: BarrierRendering(account: "first", barrier: barrier)
    )
    let secondRenderer = GfxRenderer(
      uploadStagingDirectory: secondStaging,
      deadline: 30,
      rendering: BarrierRendering(account: "second", barrier: barrier)
    )

    try await withGfxRun(
      account: TestAccount.all[0], renderer: firstRenderer, staging: firstStaging
    ) { first in
      try await withGfxRun(
        account: TestAccount.all[1], renderer: secondRenderer, staging: secondStaging
      ) { second in
        async let firstUpload: Void = {
          let node = try await first.upload("raw.nef")
          try await expectBothImages(first, of: node)
          let preview = try #require(try await first.previewSize(of: node.handle))
          #expect(preview.width == 1000 && preview.height == 665, "the first Account's preview")
        }()
        async let secondUpload: Void = {
          let node = try await second.upload(fileAt: square, as: "square.tiff")
          try await expectBothImages(second, of: node)
          let preview = try #require(try await second.previewSize(of: node.handle))
          #expect(preview.width == 1000 && preview.height == 1000, "the second Account's preview")
        }()
        _ = try await (firstUpload, secondUpload)
        #expect(!barrier.didTimeOut, "the Accounts rendered one after the other")
        print("GFX-8: both Accounts' renders met at the barrier and both uploads got both images")
      }
    }
  }

  /// The note's numbers: the same two Accounts, large files, no barrier. It runs
  /// only when the measurement is asked for, and prints how many pairs of render
  /// windows overlapped.
  @Test(
    "GFX-8 measurement: two Accounts' render windows overlap without a barrier",
    .enabled(if: GfxMeasurement.isEnabled)
  )
  func concurrentRenderWindows() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    // Two large files of different shapes, so each Account's images prove whose
    // render they came from.
    let firstLarge = try makeTIFF(width: 16_000, height: 12_000, in: root)
    let secondLarge = try makeTIFF(width: 16_000, height: 10_000, in: root)
    let firstRecorder = RecordingRendering()
    let secondRecorder = RecordingRendering()
    let firstStaging = root.appendingPathComponent("First", isDirectory: true)
    let secondStaging = root.appendingPathComponent("Second", isDirectory: true)
    let firstRenderer = GfxRenderer(
      uploadStagingDirectory: firstStaging, deadline: 60, rendering: firstRecorder)
    let secondRenderer = GfxRenderer(
      uploadStagingDirectory: secondStaging, deadline: 60, rendering: secondRecorder)

    try await withGfxRun(
      account: TestAccount.all[0], renderer: firstRenderer, staging: firstStaging
    ) { first in
      try await withGfxRun(
        account: TestAccount.all[1], renderer: secondRenderer, staging: secondStaging
      ) { second in
        var overlapped = 0
        let pairs = 5
        for pair in 0..<pairs {
          async let firstUpload: Void = {
            let node = try await first.upload(fileAt: firstLarge, as: "large-\(pair).tiff")
            let preview = try #require(try await first.previewSize(of: node.handle))
            #expect(preview.width == 1000 && preview.height == 750, "the first Account's preview")
          }()
          async let secondUpload: Void = {
            let node = try await second.upload(fileAt: secondLarge, as: "large-\(pair).tiff")
            let preview = try #require(try await second.previewSize(of: node.handle))
            #expect(preview.width == 1000 && preview.height == 625, "the second Account's preview")
          }()
          _ = try await (firstUpload, secondUpload)
          let firstWindow = try #require(firstRecorder.recorded.last)
          let secondWindow = try #require(secondRecorder.recorded.last)
          let firstEnd = try #require(firstWindow.completed)
          let secondEnd = try #require(secondWindow.completed)
          let didOverlap = firstWindow.started < secondEnd && secondWindow.started < firstEnd
          if didOverlap { overlapped += 1 }
          func millis(_ date: Date, since start: Date) -> String {
            String(format: "%.0f", date.timeIntervalSince(start) * 1000)
          }
          let start = min(firstWindow.started, secondWindow.started)
          print(
            """
            pair \(pair): first \(millis(firstWindow.started, since: start)) to \
            \(millis(firstEnd, since: start)) ms, second \
            \(millis(secondWindow.started, since: start)) to \
            \(millis(secondEnd, since: start)) ms, overlap \(didOverlap)
            """
          )
        }
        print("measurement: \(overlapped) of \(pairs) pairs of render windows overlapped")
      }
    }
  }

  /// Starts an upload and never waits for it, because GFX-9 releases the client
  /// while the upload renders. The async form would hold the client until the
  /// upload ends.
  private func startUploadWithoutWaiting(
    _ client: KumoMegaClient, path: String, name: String, parent: UInt64
  ) {
    client.uploadFile(atPath: path, name: name, parent: parent, cancelToken: 0, progress: nil) {
      _, _ in
    }
  }

  @Test("GFX-9: a client released during a render keeps its renderer alive")
  func teardownDuringRender() async throws {
    let credentials = try TestAccount.all[0].credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let staging = directory.url.appendingPathComponent("Uploads", isDirectory: true)
    let started = Flag()
    let completed = Flag()
    let renderer = GfxRenderer(
      uploadStagingDirectory: staging,
      deadline: 30,
      rendering: StartedRendering(started: started, completed: completed)
    )
    var maybeClient: KumoMegaClient? = KumoMegaClient(
      basePath: try directory.makeCacheDirectory().path,
      accountLabel: nil,
      gfx: MegaGfxBridge(renderer: renderer, logger: nil)
    )
    let client = try #require(maybeClient)
    let session = try await signIn(client, credentials)
    try await fetchNodes(client)
    let root = try await rootNode(client)
    let tests = try await findOrCreateFolder(
      named: MegaTestRun.testsFolderName, in: root.handle, client: client)
    let run = try await createFolder(named: MegaTestRun.runID(), in: tests.handle, client: client)

    let large = try makeTIFF(width: 16_000, height: 12_000, in: directory.url)
    let clone = try TestSamples.stage(
      fileAt: large, as: "large.tiff", into: staging, domain: "domain")
    startUploadWithoutWaiting(
      client, path: clone.path.path, name: clone.cloudName, parent: run.handle)

    #expect(await waitFor(started, timeout: 20), "the render never started")
    // The only strong reference goes away while the render is in progress. The
    // client destroys its MegaApi first, which joins the graphics thread, and
    // the renderer last.
    maybeClient = nil
    #expect(await waitFor(completed, timeout: 20), "the render never finished")
    try await Task.sleep(for: .seconds(1))
    print("GFX-9: the render finished after the client was released")

    let cleanup = KumoMegaClient(
      basePath: try directory.makeCacheDirectory().path, accountLabel: nil, gfx: nil)
    try await resume(cleanup, session: session)
    try await fetchNodes(cleanup)
    try await removeNode(cleanup, handle: run.handle)
    try await logout(cleanup)
  }
}

/// A one-way flag the async test polls, so no thread blocks on another.
final class Flag: @unchecked Sendable {
  private let value = Mutex<Bool>(false)

  var isSet: Bool { value.withLock { $0 } }

  func set() {
    value.withLock { $0 = true }
  }
}

/// Signals when a render starts and when it completes.
final class StartedRendering: GfxRendering, @unchecked Sendable {
  private let started: Flag
  private let completed: Flag
  private let inner: any GfxRendering = QuickLookGfxRendering()

  init(started: Flag, completed: Flag) {
    self.started = started
    self.completed = completed
  }

  func render(
    fileAt url: URL,
    contentType: UTType?,
    completion: @escaping @Sendable (CGImage?, (any Error)?) -> Void
  ) -> any GfxRenderCancellation {
    started.set()
    return inner.render(fileAt: url, contentType: contentType) { image, error in
      self.completed.set()
      completion(image, error)
    }
  }
}

enum GfxTestError: Error, CustomStringConvertible {
  case failed(String)

  var description: String {
    switch self {
    case .failed(let message): return message
    }
  }
}

func waitFor(_ flag: Flag, timeout: TimeInterval) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if flag.isSet { return true }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return false
}

/// The measurement runs only when its marker file exists, so the suites never
/// spend the extra uploads. Create the file, run the suite, then delete it.
enum GfxMeasurement {
  static var marker: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kumo-gfx-measure")
  }

  static var isEnabled: Bool {
    FileManager.default.fileExists(atPath: marker.path)
  }
}

func temporaryRoot() throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("KumoGfxSDKTests-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}
