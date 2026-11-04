import AppKit
import Foundation
import Testing

/// The scenarios that only fileproviderd decides: opening a Placeholder
/// downloads it, with or without Kumo running, and Remove Download turns it
/// back into one (ADR-0002, ADR-0013).
@Suite("Downloads live", .serialized)
struct DownloadLiveTests {
  /// Small enough to download in a moment; the manual Finder pass uses the
  /// 57 MB photo for a visible progress bar.
  private let itemPath = "Documents/Reports/q3.rtf"

  @Test("OPEN-1: opening a Placeholder downloads it", .scenario("OPEN-1"))
  func openingAPlaceholderDownloadsIt() async throws {
    try await withLiveApp { app, email, _, _ in
      let folder = try app.driveFolder(for: email)
      let url = Self.itemURL(folder: folder, path: itemPath)
      try await waitForVisiblePath(url)
      let opener = OpenedApp()
      defer { opener.quit() }
      try await Self.ensurePlaceholder(app, url: url, account: email, path: itemPath)
      let before = try app.evaluate(path: url)
      #expect(before.isDownloaded == false, "the file started downloaded")
      try opener.openWithTextEdit(url)

      try await Self.waitForMaterialization(app, url: url, downloaded: true)
      let after = try app.evaluate(path: url)
      #expect(after.isDownloaded == true, "opening the file did not download it")
      print("OPEN-1: \(url.path) downloaded after opening")
    }
  }

  @Test(
    "OPEN-2: with Kumo quit, opening a Placeholder starts it and downloads the file",
    .scenario("OPEN-2")
  )
  func openingStartsKumo() async throws {
    try await withLiveApp { app, email, _, _ in
      let folder = try app.driveFolder(for: email)
      let url = Self.itemURL(folder: folder, path: itemPath)
      try await waitForVisiblePath(url)
      let opener = OpenedApp()
      defer { opener.quit() }
      try await Self.ensurePlaceholder(app, url: url, account: email, path: itemPath)

      app.stopAllCopies()
      try await Task.sleep(for: .milliseconds(500))
      #expect(
        NSRunningApplication.runningApplications(
          withBundleIdentifier: LiveApp.bundleIdentifier
        ).isEmpty, "Kumo Dev was still running before the open")
      try opener.openWithTextEdit(url)

      try await Self.waitForMaterialization(app, url: url, downloaded: true)
      let running = NSRunningApplication.runningApplications(
        withBundleIdentifier: LiveApp.bundleIdentifier
      )
      #expect(!running.isEmpty, "opening the file did not start Kumo Dev")
      print("OPEN-2: \(url.path) downloaded and \(running.count) Kumo Dev process started")
    }
  }

  @Test(
    "OPEN-3: Remove Download leaves a Placeholder that downloads again",
    .scenario("OPEN-3")
  )
  func removeDownloadAndReopen() async throws {
    try await withLiveApp { app, email, _, _ in
      let folder = try app.driveFolder(for: email)
      let url = Self.itemURL(folder: folder, path: itemPath)
      try await waitForVisiblePath(url)
      let opener = OpenedApp()
      defer { opener.quit() }
      try await Self.ensurePlaceholder(app, url: url, account: email, path: itemPath)
      try opener.openWithTextEdit(url)
      try await Self.waitForMaterialization(app, url: url, downloaded: true)
      opener.quit()

      try app.evict(account: email, path: itemPath)
      try await Self.waitForMaterialization(app, url: url, downloaded: false)
      #expect(try app.evaluate(path: url).isDownloaded == false, "Remove Download kept the bytes")

      try opener.openWithTextEdit(url)
      try await Self.waitForMaterialization(app, url: url, downloaded: true)
      print("OPEN-3: \(url.path) evicted and downloaded again")
    }
  }

  private static func itemURL(folder: URL, path: String) -> URL {
    var url = folder
    for component in path.split(separator: "/") {
      url.appendPathComponent(String(component))
    }
    return url
  }

  /// A previous test may have left the file downloaded, and the system only
  /// calls `fetchContents` for a Placeholder.
  private static func ensurePlaceholder(
    _ app: LiveApp,
    url: URL,
    account: String,
    path: String
  ) async throws {
    guard try app.evaluate(path: url).isDownloaded == true else { return }
    try app.evict(account: account, path: path)
    try await waitForMaterialization(app, url: url, downloaded: false)
    // fileproviderd settles the evicted item before the next read; a read in
    // that instant fails without calling the extension.
    try await Task.sleep(for: .milliseconds(800))
  }

  private static func waitForMaterialization(
    _ app: LiveApp,
    url: URL,
    downloaded: Bool,
    timeout: TimeInterval = 180
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.evaluate(path: url).isDownloaded == downloaded {
        return
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected(
      "\(url.path) never became \(downloaded ? "downloaded" : "a Placeholder")"
    )
  }
}

private final class OpenResult: @unchecked Sendable {
  private let lock = NSLock()
  private var storedError: (any Error)?
  private var storedApp: NSRunningApplication?

  var error: (any Error)? {
    lock.lock()
    defer { lock.unlock() }
    return storedError
  }

  var app: NSRunningApplication? {
    lock.lock()
    defer { lock.unlock() }
    return storedApp
  }

  func store(_ app: NSRunningApplication?, _ error: (any Error)?) {
    lock.lock()
    storedApp = app
    storedError = error
    lock.unlock()
  }
}

/// Opens a file in TextEdit. Live tests own TextEdit: a stale instance can
/// hold an old document window, and `open` then brings that window forward
/// without reading the file, so no `fetchContents` happens. Every instance is
/// quit before the open and after the test.
private final class OpenedApp {
  init() {
    Self.quitAll()
  }

  func openWithTextEdit(_ url: URL) throws {
    guard
      let textEdit = NSWorkspace.shared.urlForApplication(
        withBundleIdentifier: "com.apple.TextEdit")
    else {
      throw LiveFailure.unexpected("TextEdit is not installed")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    // LaunchServices can still report the previous TextEdit as running for a
    // moment after it exits. An open then reaches that dead instance; retry
    // while the open result says the receiving application is terminated.
    for attempt in 0..<3 {
      let semaphore = DispatchSemaphore(value: 0)
      let result = OpenResult()
      NSWorkspace.shared.open(
        [url],
        withApplicationAt: textEdit,
        configuration: configuration
      ) { app, error in
        result.store(app, error)
        semaphore.signal()
      }
      guard semaphore.wait(timeout: .now() + 30) == .success else {
        throw LiveFailure.unexpected("TextEdit did not answer for \(url.path)")
      }
      if let failure = result.error {
        throw LiveFailure.unexpected("TextEdit failed to open \(url.path): \(failure)")
      }
      if let app = result.app, app.isTerminated {
        if attempt < 2 {
          Thread.sleep(forTimeInterval: 0.2)
        }
        continue
      }
      return
    }
    throw LiveFailure.unexpected("TextEdit did not accept \(url.path)")
  }

  func quit() {
    Self.quitAll()
  }

  private static func quitAll() {
    let applications = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.TextEdit"
    )
    for application in applications {
      application.terminate()
    }
    waitForQuit(timeout: 10)
    let stubborn = NSRunningApplication.runningApplications(
      withBundleIdentifier: "com.apple.TextEdit")
    for application in stubborn {
      application.forceTerminate()
    }
    if !stubborn.isEmpty {
      waitForQuit(timeout: 5)
    }
  }

  private static func waitForQuit(timeout: TimeInterval) {
    let deadline = Date().addingTimeInterval(timeout)
    while !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit")
      .isEmpty, Date() < deadline
    {
      Thread.sleep(forTimeInterval: 0.1)
    }
  }
}
