import AppKit
import Foundation
import KumoLogic
import Testing

/// ADR-0018 on a real Drive: two readers of one file, a POSIX reader and mpv
/// streaming the sample video through `fetchPartialContents`, and the Streaming
/// row. Each run works inside its `/Kumo tests/<run id>/` folder.
@Suite("Streams live", .serialized)
struct StreamLiveTests {
  private static let sampleVideo = "Videos/large-test-pattern.mp4"
  private static let mpvPath = "/opt/homebrew/bin/mpv"

  @Test(
    "STREAM-6: two readers read one file at once",
    .scenario("STREAM-6")
  )
  func twoReadersReadOneFile() async throws {
    try await withLiveApp { app, email, _, _ in
      let drive = try app.driveFolder(for: email)
      let url = try driveURL(drive, Self.sampleVideo)
      try await waitForVisiblePath(url)
      if try app.evaluate(path: url).isDownloaded == true {
        try app.evict(account: email, path: Self.sampleVideo)
        try await Self.waitForMaterialized(app, url: url, downloaded: false)
        try await Task.sleep(for: .milliseconds(800))
      }

      let logStart = Date()
      let firstOutput = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream6-a-\(UUID().uuidString)")
      let secondOutput = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream6-b-\(UUID().uuidString)")
      defer {
        try? FileManager.default.removeItem(at: firstOutput)
        try? FileManager.default.removeItem(at: secondOutput)
      }
      // Two readers of one file at once, each with its own read-ahead.
      let readers = [
        try Self.startReader(url: url, output: firstOutput, skipMiB: 100),
        try Self.startReader(url: url, output: secondOutput, skipMiB: 300),
      ]
      for reader in readers {
        try await Self.waitForExit(reader, timeout: 300, what: "a reader of the sample video")
        #expect(reader.terminationStatus == 0, "a reader failed with \(reader.terminationStatus)")
      }

      let log = try Self.captureLog(from: logStart, name: "stream6-log.txt")
      let partials = Self.count("answer=fetchPartialContents", in: log)
      let fulls = Self.count("answer=fetchContents", in: log)
      let materializationFailures = Self.count("materializationFailed", in: log)
      print(
        "STREAM-6: readers finished; fetchPartialContents \(partials), fetchContents \(fulls), "
          + "materializationFailed \(materializationFailures)"
      )

      // Each range read again on its own must hold the bytes the concurrent
      // reader got, so both readers read the file's own content.
      let first = FileManager.default.contents(atPath: firstOutput.path) ?? Data()
      let second = FileManager.default.contents(atPath: secondOutput.path) ?? Data()
      #expect(first.count == 4 << 20, "the first reader got \(first.count) bytes")
      #expect(second.count == 4 << 20, "the second reader got \(second.count) bytes")
      let againA = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream6-again-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: againA) }
      let again = try Self.startReader(url: url, output: againA, skipMiB: 100)
      try await Self.waitForExit(again, timeout: 120, what: "the second read of 100 MiB")
      #expect(
        FileManager.default.contents(atPath: againA.path) ?? Data() == first,
        "the two reads of 100 MiB returned different bytes"
      )
      let downloaded = try app.evaluate(path: url).isDownloaded
      print(
        "STREAM-6: path taken "
          + "\(materializationFailures > 0 ? "materializationFailed" : "partial"); "
          + "downloaded=\(downloaded)"
      )
    }
  }

  @Test(
    "STREAM-7: a POSIX reader and mpv stream the sample video through fetchPartialContents",
    .scenario("STREAM-7")
  )
  func posixReaderAndMpvStreamTheSampleVideo() async throws {
    try await withLiveApp { app, email, _, _ in
      let drive = try app.driveFolder(for: email)
      let url = try driveURL(drive, Self.sampleVideo)
      try await waitForVisiblePath(url)
      if try app.evaluate(path: url).isDownloaded == true {
        try app.evict(account: email, path: Self.sampleVideo)
        try await Self.waitForMaterialized(app, url: url, downloaded: false)
        try await Task.sleep(for: .milliseconds(800))
      }

      let logStart = Date()
      let output = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream7-\(UUID().uuidString)")
      let second = FileManager.default.temporaryDirectory
        .appendingPathComponent("stream7-again-\(UUID().uuidString)")
      defer {
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.removeItem(at: second)
      }
      let reader = try Self.startReader(url: url, output: output, skipMiB: 100)
      try await Self.waitForExit(reader, timeout: 240, what: "the POSIX reader")
      #expect(reader.terminationStatus == 0, "the POSIX reader failed")
      let again = try Self.startReader(url: url, output: second, skipMiB: 100)
      try await Self.waitForExit(again, timeout: 60, what: "the second POSIX reader")
      #expect(again.terminationStatus == 0, "the second POSIX reader failed")
      let firstBytes = FileManager.default.contents(atPath: output.path) ?? Data()
      #expect(firstBytes.count == 4 << 20, "the POSIX reader got \(firstBytes.count) bytes")
      #expect(
        FileManager.default.contents(atPath: second.path) ?? Data() == firstBytes,
        "the second read of the same range returned other bytes"
      )
      #expect(
        try app.evaluate(path: url).isDownloaded == false,
        "a streamed read downloaded the whole file"
      )

      // The Streaming row: the Account, the bytes fetched, no Cancel, and no
      // history once it goes.
      let streaming = try await Self.waitForStreamingRow(
        app, account: email, name: "large-test-pattern.mp4", timeout: 30)
      let live = try #require(streaming.live.first { $0.name == "large-test-pattern.mp4" })
      #expect(live.direction == "stream", "the row's direction is \(live.direction)")
      #expect(live.transferred > 0, "the Streaming row reported no bytes fetched")
      let snapshot = streaming.snapshot
      let model = try #require(
        snapshot.live.first { $0.name == "large-test-pattern.mp4" })
      #expect(model.showsCancel == false, "the Streaming row offered Cancel")
      print(
        "STREAM-7: Streaming row account=\(streaming.account ?? "nil") name=\(live.name) "
          + "bytes=\(live.transferred) cancel=\(model.showsCancel)"
      )
      let rowGone = try await Self.waitForRowToGo(
        app, account: email, name: "large-test-pattern.mp4", timeout: 90)
      #expect(rowGone, "the Streaming row stayed 90 seconds after the last call")
      let after = try app.transfers(account: email).snapshot
      #expect(
        after.history.contains { $0.direction == .stream } == false,
        "the Streaming row left a history entry"
      )

      // mpv starts the 602 MB video within seconds through the same path.
      let elapsed = try Self.playWithMPV(url: url)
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
      #expect(fulls == 0, "the run log holds \(fulls) whole fetchContents requests")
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
    try process.run()
    return process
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

  private static func slice(of source: URL, skipMiB: Int, countMiB: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(skipMiB) << 20)
    return try handle.read(upToCount: countMiB << 20) ?? Data()
  }

  private static func playWithMPV(url: URL) throws -> TimeInterval {
    guard FileManager.default.isExecutableFile(atPath: mpvPath) else {
      throw LiveFailure.unexpected("mpv is not at \(mpvPath)")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: mpvPath)
    process.arguments = [
      "--no-config",
      "--really-quiet",
      "--vo=null",
      "--ao=null",
      "--frames=1",
      url.path,
    ]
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
      throw LiveFailure.unexpected("mpv failed with \(process.terminationStatus)")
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

  // MARK: - Waiting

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
