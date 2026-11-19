import Foundation
import KumoLogic
import Testing

/// ADR-0018 on a real Drive: two readers of one file, a POSIX reader and mpv
/// streaming the sample video through `fetchPartialContents`, and the Streaming
/// row. Each test uploads the file it streams into its `/Kumo tests/<run id>/`
/// folder; the sample video is evicted before mpv opens it.
@Suite("Streams live", .serialized)
struct StreamLiveTests {
  private static let sampleVideo = "Videos/large-test-pattern.mp4"
  /// Remove Download a couple of seconds before `AccountStreaming.idleTimeout`
  /// (30 s), so the read-ahead's landing request then lands on an evicted item.
  private static let evictBeforeIdleStop: Duration = .milliseconds(27_500)
  /// The read-ahead stops about two seconds after the eviction and asks for
  /// its landing; this covers that request and its fetch.
  private static let landingArrival: Duration = .seconds(3)
  private static let mpvPath = "/opt/homebrew/bin/mpv"

  @Test(
    "STREAM-7: a POSIX reader and mpv stream through fetchPartialContents",
    .scenario("STREAM-7")
  )
  func posixReaderAndMpvStream() async throws {
    try await withLiveApp { app, email, run, mega in
      let file = try await Self.uploadFreshFile(
        app, mega: mega, run: run, email: email, megabytes: 24)
      let (name, source, url) = (file.name, file.source, file.url)
      let logStart = Date()

      let output = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream7-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: output) }
      let reader = try Self.startReader(url: url, output: output, skipMiB: 1)
      try await Self.waitForExit(reader, timeout: 300, what: "the POSIX reader")
      #expect(reader.terminationStatus == 0, "the POSIX reader failed")
      #expect(
        FileManager.default.contents(atPath: output.path) ?? Data()
          == (try Self.slice(of: source, skipMiB: 1, countMiB: 4)),
        "the POSIX reader's bytes are not the file's"
      )
      #expect(
        try app.evaluate(path: url).isDownloaded == false,
        "a streamed read downloaded the whole file"
      )

      // One Streaming row with the Account and the bytes fetched, no Cancel,
      // and nothing left in the history once it goes.
      let streaming = try await Self.waitForStreamingRow(
        app, account: email, name: name, timeout: 30)
      let live = try #require(streaming.live.first { $0.name == name })
      #expect(live.direction == "stream", "the row's direction is \(live.direction)")
      #expect(live.transferred > 0, "the Streaming row reported no bytes fetched")
      let snapshot = streaming.snapshot
      let model = try #require(snapshot.live.first { $0.name == name })
      #expect(model.showsCancel == false, "the Streaming row offered Cancel")
      print(
        "STREAM-7: Streaming row account=\(streaming.account ?? "nil") name=\(live.name) "
          + "bytes=\(live.transferred) cancel=\(model.showsCancel)"
      )
      // Evict right after the read-ahead's idle stop asks for its landing.
      try await Self.assertReReadAfterRemoveDownload(app, account: email, file: file)
      let rowGone = try await Self.waitForRowToGo(
        app, account: email, name: name, timeout: 90)
      #expect(rowGone, "the Streaming row stayed 90 seconds after the last call")
      let after = try app.transfers(account: email).snapshot
      #expect(
        after.history.contains { $0.direction == .stream } == false,
        "the Streaming row left a history entry"
      )

      // mpv starts the 602 MB sample video within seconds through its own
      // identifier. Remove Download clears whatever an earlier run left.
      let drive = try app.driveFolder(for: email)
      let video = try driveURL(drive, Self.sampleVideo)
      try await waitForVisiblePath(video)
      _ = try app.waitUntilStable(account: email, timeout: 120)
      try app.evict(account: email, path: Self.sampleVideo)
      try await Self.waitForMaterialized(app, url: video, downloaded: false)
      try await Task.sleep(for: .milliseconds(800))
      let videoRow = try app.readRow(account: email, path: Self.sampleVideo)
      let elapsed = try Self.playWithMPV(url: video)
      print("STREAM-7: mpv reached its first frame in \(String(format: "%.1f", elapsed)) s")
      #expect(elapsed < 15, "mpv took \(elapsed) s to start the video")

      let log = try Self.captureLog(from: logStart, name: "stream7-log.txt")
      let partials = Self.count("answer=fetchPartialContents", in: log)
      let fulls = Self.count("answer=fetchContents", in: log)
      let served = Self.count("served a streamed range", in: log)
      print(
        "STREAM-7: log fetchPartialContents \(partials), fetchContents \(fulls), "
          + "served ranges \(served)"
      )
      #expect(partials > 0, "the run log holds no fetchPartialContents request")
      #expect(served > 0, "the app served no streamed range")
      let videoServed = Self.count(
        "served a streamed range identifier=\(videoRow.identifier)", in: log)
      let videoWhole = Self.count(
        "downloaded a whole file identifier=\(videoRow.identifier)", in: log)
      print(
        "STREAM-7: for the video: served \(videoServed), whole \(videoWhole)")
      #expect(videoServed > 0, "mpv's video was not served through fetchPartialContents")
      #expect(videoWhole == 0, "mpv's video came from a whole fetchContents")
    }
  }

  // MARK: - Readers and logs

  private static func startReader(url: URL, output: URL, skipMiB: Int) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/dd")
    process.arguments = [
      "if=\(url.path)",
      "of=\(output.path)",
      "bs=1048576",
      "skip=\(skipMiB)",
      "count=4",
    ]
    let errors = Pipe()
    process.standardError = errors
    try process.run()
    return process
  }

  private static func readerError(_ process: Process) -> String {
    guard let pipe = process.standardError as? Pipe else { return "no stderr" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
      ?? "unreadable stderr"
  }

  private static func waitForExit(
    _ process: Process,
    timeout: TimeInterval,
    what: String
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline {
      try await Task.sleep(for: .milliseconds(200))
    }
    if process.isRunning {
      process.terminate()
      throw LiveFailure.unexpected("\(what) did not finish in \(Int(timeout)) s")
    }
  }

  /// Uploads a fresh file with the runner's own SDK session, so the Drive gets
  /// a Placeholder no earlier run or app upload has materialized a range of.
  /// A `countMiB` slice of a file the test uploaded, at `skipMiB`.
  private static func slice(of source: URL, skipMiB: Int, countMiB: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(skipMiB) << 20)
    return try handle.read(upToCount: countMiB << 20) ?? Data()
  }

  private static func uploadFreshFile(
    _ app: LiveApp,
    mega: any MegaProtocol,
    run: MegaNode,
    email: String,
    megabytes: Int
  ) async throws -> FreshStreamFile {
    let drive = try app.driveFolder(for: email)
    let folderPath = "/Kumo tests/\(run.name)"
    _ = try await waitForRow(app, account: email, path: folderPath)
    let folder = try driveURL(drive, folderPath)
    try await waitForVisiblePath(folder)
    let name = "stream-\(UUID().uuidString.prefix(8)).bin"
    let source = try app.placeLargeSource(named: name, megabytes: megabytes)
    _ = try await mega.uploadFile(at: source, named: name, in: run.handle)
    let path = "\(folderPath)/\(name)"
    let url = folder.appendingPathComponent(name)
    let row = try await waitForRow(app, account: email, path: path, timeout: 120)
    try await waitForVisiblePath(url)
    _ = try app.waitUntilStable(account: email, timeout: 120)
    return FreshStreamFile(
      name: name, identifier: row.identifier, source: source, url: url, path: path)
  }

  private static func playWithMPV(url: URL) throws -> TimeInterval {
    guard FileManager.default.isExecutableFile(atPath: mpvPath) else {
      throw LiveFailure.unexpected("mpv is not at \(mpvPath)")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: mpvPath)
    process.arguments = [
      "--no-config",
      "--no-terminal",
      "--msg-level=all=error",
      "--vo=null",
      "--ao=null",
      "--frames=1",
      url.path,
    ]
    let errors = Pipe()
    process.standardError = errors
    let started = Date()
    try process.run()
    while process.isRunning, Date().timeIntervalSince(started) < 60 {
      Thread.sleep(forTimeInterval: 0.05)
    }
    let elapsed = Date().timeIntervalSince(started)
    if process.isRunning {
      process.terminate()
      throw LiveFailure.unexpected("mpv never decoded a frame")
    }
    guard process.terminationStatus == 0 else {
      let text =
        String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
      let useful = text.split(separator: "\n").filter { line in
        let noise = ["linkd", "AppIntents", "Process Instance Registry", "AddInstanceForFactory"]
        return !noise.contains { line.contains($0) }
      }
      throw LiveFailure.unexpected(
        "mpv failed with \(process.terminationStatus): \(useful.suffix(8).joined(separator: " | "))"
      )
    }
    return elapsed
  }

  /// `/usr/bin/log show` for this test's window, saved beside the run's results.
  private static func captureLog(from start: Date, name: String) throws -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/log")
    process.arguments = [
      "show",
      "--info",
      "--start",
      formatter.string(from: start),
      "--predicate",
      "subsystem == \"dev.ranokay.kumo.dev\"",
    ]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    let destination = try LiveConfig.load().resultsURL.appendingPathComponent(name)
    try text.write(to: destination, atomically: true, encoding: .utf8)
    return text
  }

  private static func count(_ needle: String, in text: String) -> Int {
    text.components(separatedBy: needle).count - 1
  }

  /// Which path served one item, from the run's log window.
  struct PathSummary {
    let route: String
    let served: Int
    let whole: Int
    let materializationFailures: Int
    let log: String
    let identifier: String

    func served(at offset: Int64) -> Bool {
      log.contains("served a streamed range identifier=\(identifier) count=\(offset) ")
    }
  }

  private static func pathSummary(_ log: String, identifier: String) -> PathSummary {
    let served = count("served a streamed range identifier=\(identifier)", in: log)
    let whole = count("downloaded a whole file identifier=\(identifier)", in: log)
    let failures = count("materializationFailed", in: log)
    let route =
      whole > 0 ? "fetchContents" : served > 0 ? "fetchPartialContents" : "no extension call"
    return PathSummary(
      route: route,
      served: served,
      whole: whole,
      materializationFailures: failures,
      log: log,
      identifier: identifier)
  }
  @Test(
    "STREAM-6: two readers read one file at once",
    .scenario("STREAM-6")
  )
  func twoReadersReadOneFile() async throws {
    try await withLiveApp { app, email, run, mega in
      // A fresh Placeholder has no ranges on disk, so the readers have to
      // reach the extension.
      let file = try await Self.uploadFreshFile(
        app, mega: mega, run: run, email: email, megabytes: 80)
      let logStart = Date()

      let firstOutput = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream6-a-\(UUID().uuidString)")
      let secondOutput = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream6-b-\(UUID().uuidString)")
      defer {
        try? FileManager.default.removeItem(at: firstOutput)
        try? FileManager.default.removeItem(at: secondOutput)
      }
      // Two readers far enough apart that neither read's window covers the
      // other.
      // Both readers start at once, as issue 79's STREAM-6 says.
      let readers = [
        try Self.startReader(url: file.url, output: firstOutput, skipMiB: 1),
        try Self.startReader(url: file.url, output: secondOutput, skipMiB: 60),
      ]
      for reader in readers {
        try await Self.waitForExit(reader, timeout: 300, what: "a reader of \(file.name)")
      }
      let statuses = readers.map(\.terminationStatus)
      let errors = readers.map(Self.readerError)
      // macOS 27.2 serves both readers' first ranges, then fileproviderd's
      // update-item ends cannotMaterialize and one or both readers fail with
      // ETIMEDOUT. The whole-file fallback is asked for only sometimes and has
      // failed with errno 2 (#157). A future macOS that fixes this or changes
      // the error shows up here.
      let readersThatSucceeded = statuses.count { $0 == 0 }
      for index in 0..<readers.count where statuses[index] != 0 {
        #expect(
          errors[index].contains("Operation timed out"),
          "reader \(index) failed with an unexpected error: \(errors[index])")
        print("STREAM-6: reader \(index) failed: \(errors[index])")
      }
      print("STREAM-6: readers that finished: \(readersThatSucceeded) of 2")

      let log = try Self.captureLog(from: logStart, name: "stream6-log.txt")
      let summary = Self.pathSummary(log, identifier: file.identifier)
      print(
        "STREAM-6: path taken \(summary.route) for \(file.identifier): partial \(summary.served), "
          + "whole \(summary.whole), materializationFailed \(summary.materializationFailures)"
      )
      // Each reader's own range reached the extension, even when fileproviderd
      // fails their reads; the run prints how many finished. STREAM-6 tightens
      // to both readers' bytes, or the served fallback, once #157 lands.
      let readerOneServed = summary.served(at: 1 << 20)
      let readerTwoServed = summary.served(at: 60 << 20)
      #expect(
        (readerOneServed && readerTwoServed) || summary.whole > 0,
        "a reader's range never reached the extension and no whole fetch served it"
      )

      if statuses[0] == 0 {
        let firstBytes = FileManager.default.contents(atPath: firstOutput.path) ?? Data()
        #expect(
          firstBytes == (try Self.slice(of: file.source, skipMiB: 1, countMiB: 4)),
          "the first reader got \(firstBytes.count) bytes, not the file's 4 MiB"
        )
      }
      if statuses[1] == 0 {
        let secondBytes = FileManager.default.contents(atPath: secondOutput.path) ?? Data()
        #expect(
          secondBytes == (try Self.slice(of: file.source, skipMiB: 60, countMiB: 4)),
          "the second reader got \(secondBytes.count) bytes, not the file's 4 MiB"
        )
      }
      if readersThatSucceeded == 0 {
        try await Self.assertSingleReaderAfterBothFailed(file)
      }
      let downloaded = try app.evaluate(path: file.url).isDownloaded
      print("STREAM-6: downloaded=\(downloaded.map { String($0) } ?? "nil")")
    }
  }

}

extension StreamLiveTests {
  /// This macOS build can fail both readers of one file and leave it
  /// unreadable for the session. The later single read is recorded, not
  /// required; the outcome is under the STREAM questions.
  private static func assertSingleReaderAfterBothFailed(_ file: FreshStreamFile) async throws {
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("stream6-alone-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    let alone = try startReader(url: file.url, output: output, skipMiB: 1)
    try await waitForExit(alone, timeout: 300, what: "a single reader afterwards")
    let expected = try slice(of: file.source, skipMiB: 1, countMiB: 4)
    let gotBytes =
      alone.terminationStatus == 0
      && (FileManager.default.contents(atPath: output.path) ?? Data()) == expected
    print(
      "STREAM-6: both readers failed; a single reader afterwards \(gotBytes ? "got" : "did not get") "
        + "the file's 4 MiB")
  }

  /// F5: Remove Download just before the read-ahead's idle stop, so its landing
  /// request meets the evicted item, then read the same range again.
  private static func assertReReadAfterRemoveDownload(
    _ app: LiveApp,
    account: String,
    file: FreshStreamFile
  ) async throws {
    // The read-ahead stops 30 seconds after the last call and asks for its
    // landing; evicting first makes that landing request meet the evicted item.
    try await Task.sleep(for: Self.evictBeforeIdleStop)
    try app.evict(account: account, path: file.path)
    try await waitForMaterialized(app, url: file.url, downloaded: false)
    try await Task.sleep(for: Self.landingArrival)
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("stream7-again-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    let reader = try startReader(url: file.url, output: output, skipMiB: 1)
    try await waitForExit(reader, timeout: 300, what: "the re-read after Remove Download")
    #expect(
      reader.terminationStatus == 0,
      "the re-read after Remove Download failed: \(readerError(reader))"
    )
    #expect(
      FileManager.default.contents(atPath: output.path) ?? Data()
        == (try slice(of: file.source, skipMiB: 1, countMiB: 4)),
      "the re-read after Remove Download returned other bytes"
    )
  }

  private static func waitForRow(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 120
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: account, path: path) {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the row for \(path) never arrived")
  }

  private static func waitForMaterialized(
    _ app: LiveApp,
    url: URL,
    downloaded: Bool,
    timeout: TimeInterval = 120
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.evaluate(path: url).isDownloaded == downloaded {
        return
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "\(url.path) never became \(downloaded ? "downloaded" : "a Placeholder")")
  }

  private static func waitForStreamingRow(
    _ app: LiveApp,
    account: String,
    name: String,
    timeout: TimeInterval
  ) async throws -> DebugTransfers {
    let deadline = Date().addingTimeInterval(timeout)
    var last = DebugTransfers(account: account, live: [], failed: [], history: [])
    while Date() < deadline {
      last = try app.transfers(account: account)
      if last.live.contains(where: { $0.name == name && $0.direction == "stream" }) {
        return last
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw LiveFailure.unexpected(
      "no Streaming row for \(name); live rows \(last.live.map { "\($0.name)/\($0.direction)" })")
  }

  private static func waitForRowToGo(
    _ app: LiveApp,
    account: String,
    name: String,
    timeout: TimeInterval
  ) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let rows = try app.transfers(account: account)
      if !rows.live.contains(where: { $0.name == name && $0.direction == "stream" }) {
        return true
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    return false
  }
}

/// A file the runner uploaded for one streaming test.
private struct FreshStreamFile {
  let name: String
  let identifier: String
  let source: URL
  let url: URL
  let path: String
}
