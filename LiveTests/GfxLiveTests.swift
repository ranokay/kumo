import AppKit
import Foundation
import KumoLogic
import Synchronization
import Testing

/// The upload scenarios only Kumo Dev's real, sandboxed processor decides: a
/// photo placed in the Drive gets both images on MEGA, and a file Kumo never
/// staged keeps none, even after Kumo downloads it (ADR-0019).
@Suite("Graphics processor live", .serialized)
struct GfxLiveTests {
  @Test(
    "GFX-7: a photo placed in the Drive uploads with both images",
    .scenario("GFX-7")
  )
  func aPhotoUploadsWithBothImages() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      let runURL = try await visibleRunFolder(app, account: email, path: runPath, drive: drive)

      let name = "photo-\(UUID().uuidString.prefix(8)).jpg"
      let source = try app.placeSource(try sample("photo.jpg"), name: name)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: source, kind: "file")

      let row = try await waitForRow(app, account: email, path: "\(runPath)/\(name)")
      #expect(row.kind == "file")
      let url = runURL.appendingPathComponent(name)
      _ = try await waitForUploaded(app, url: url, identifier: row.identifier)

      let images = try cli.run(["images", "\(runPath)/\(name)", imagesDirectory()])
      #expect(images.contains("IMAGE kind=thumbnail format=public.jpeg width=200 height=200"))
      #expect(images.contains("IMAGE kind=preview"))
      #expect(images.contains("width=1000"))
      print("GFX-7: \(name) uploaded with both images: \(images)")
    }
  }

  @Test(
    "GFX-5: a file uploaded outside the staging folder gets no images, and downloading it adds none",
    .scenario("GFX-5")
  )
  func downloadedFileKeepsNoImages() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      let runURL = try await visibleRunFolder(app, account: email, path: runPath, drive: drive)

      // The CLI is a second writer. Its upload never touches Kumo's staging
      // folder, so Kumo's processor never sees it.
      let name = "outside-\(UUID().uuidString.prefix(8)).jpg"
      let source = try app.placeSource(try sample("photo.jpg"), name: name)
      defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
      _ = try cli.run(["add", runPath, source.path])
      let cloudName = source.lastPathComponent
      let url = runURL.appendingPathComponent(cloudName)
      try await waitForVisiblePath(url, timeout: 120)
      let before = try cli.run(["images", "\(runPath)/\(cloudName)", imagesDirectory()])
      #expect(before.contains("IMAGE kind=thumbnail none"))
      #expect(before.contains("IMAGE kind=preview none"))

      // Opening the Placeholder makes Kumo download it. Its processor refuses
      // the download path, so MEGA gains no images.
      let opener = OpenedPreview()
      defer { opener.quit() }
      try opener.open(url)
      try await waitForDownload(app, url: url, path: "\(runPath)/\(cloudName)")
      // The note measured the SDK's fill-in at 0.5 to 1.3 s after a download.
      try await Task.sleep(for: .seconds(10))
      let after = try cli.run(["images", "\(runPath)/\(cloudName)", imagesDirectory()])
      #expect(after.contains("IMAGE kind=thumbnail none"), "the download added a thumbnail")
      #expect(after.contains("IMAGE kind=preview none"), "the download added a preview")
      print("GFX-5: \(cloudName) downloaded and kept no images: \(after)")
    }
  }
}

extension GfxLiveTests {
  /// Reads one of the committed samples and appends random bytes, so MEGA never
  /// answers the upload with a server-side copy.
  func sample(_ name: String) throws -> Data {
    var data = try Data(contentsOf: TestSamples.url(name))
    data.append(TestSamples.randomBytes(count: 16))
    return data
  }

  func imagesDirectory() -> String {
    let url =
      (try? LiveConfig.load())?.resultsURL.appendingPathComponent(
        "gfx-\(UUID().uuidString.prefix(8))", isDirectory: true)
      ?? FileManager.default.temporaryDirectory.appendingPathComponent(
        "kumo-gfx-\(UUID().uuidString)", isDirectory: true)
    return url.path
  }

  /// Waits until the run folder is visible in the Drive, so a placed item has a
  /// parent to land in.
  func visibleRunFolder(
    _ app: LiveApp, account: String, path: String, drive: URL
  ) async throws -> URL {
    _ = try await waitForRow(app, account: account, path: path)
    var url = drive
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    try await waitForVisiblePath(url)
    return url
  }

  func waitForRow(
    _ app: LiveApp, account: String, path: String, timeout: TimeInterval = 120
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try app.row(account: account, path: path) {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("\(path) never reached the store")
  }

  func waitForUploaded(
    _ app: LiveApp, url: URL, identifier: String, timeout: TimeInterval = 180
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let item = try? app.evaluate(path: url),
        item.identifier == identifier,
        item.isUploaded == true
      {
        return item
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected("\(url.path) never finished uploading")
  }

  func waitForDownload(
    _ app: LiveApp, url: URL, path: String, timeout: TimeInterval = 180
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.evaluate(path: url).isDownloaded == true {
        return
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected("\(path) never downloaded")
  }
}

/// Opens a file in Preview. Live tests own Preview, as the download tests own
/// TextEdit: a stale window would come forward without reading the file.
private final class OpenedPreview {
  init() {
    Self.quitAll()
  }

  func open(_ url: URL) throws {
    let preview = URL(fileURLWithPath: "/System/Applications/Preview.app")
    let semaphore = DispatchSemaphore(value: 0)
    // The handler runs on another thread, and may still run after a timeout.
    let answer = Mutex<String?>(nil)
    NSWorkspace.shared.open(
      [url],
      withApplicationAt: preview,
      configuration: NSWorkspace.OpenConfiguration()
    ) { _, error in
      answer.withLock { $0 = error.map { "\($0)" } }
      semaphore.signal()
    }
    guard semaphore.wait(timeout: .now() + 30) == .success else {
      throw LiveFailure.unexpected("Preview did not answer for \(url.path)")
    }
    if let failure = answer.withLock({ $0 }) {
      throw LiveFailure.unexpected("Preview failed to open \(url.path): \(failure)")
    }
  }

  func quit() {
    Self.quitAll()
  }

  private static func quitAll() {
    let applications = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.Preview")
    for application in applications {
      application.terminate()
    }
    let deadline = Date().addingTimeInterval(10)
    while !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Preview")
      .isEmpty, Date() < deadline
    {
      Thread.sleep(forTimeInterval: 0.1)
    }
  }
}
