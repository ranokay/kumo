import AppKit
import Foundation
import KumoLogic
import Testing

/// ADR-0018 on a real Drive: two readers of one file, a POSIX reader and mpv
/// streaming the sample video through `fetchPartialContents`, and the Streaming
/// row. Each test uploads the file it streams into its `/Kumo tests/<run id>/`
/// folder, so Remove Download can clear every range and the read has to call
/// the extension; the sample video is a fixture previous runs have partly
/// cached.
@Suite("Streams live", .serialized)
struct StreamLiveTests {
  private static let sampleVideo = "Videos/large-test-pattern.mp4"
  private static let mpvPath = "/opt/homebrew/bin/mpv"

  @Test(
    "STREAM-6: two readers read one file at once",
    .scenario("STREAM-6")
  )
  func twoReadersReadOneFile() async throws {
    try await withLiveApp { app, email, run, mega in
      // A fresh Placeholder has no ranges on disk, so the readers have to
      // reach the extension; Remove Download on the 602 MB fixture leaves
      // fileproviderd failing requestMaterialization (POSIX 22) on this Mac.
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
      // The first reader's read-ahead lives on after `dd` exits, so the second
      // reader joins a file with a read-ahead already running. A short gap
      // keeps fileproviderd from failing the first read as its second reader's
      // request arrives.
      let firstReader = try Self.startReader(url: file.url, output: firstOutput, skipMiB: 1)
      try await Task.sleep(for: .seconds(3))
      let secondReader = try Self.startReader(url: file.url, output: secondOutput, skipMiB: 60)
      for reader in [firstReader, secondReader] {
        try await Self.waitForExit(reader, timeout: 300, what: "a reader of \(file.name)")
        #expect(reader.terminationStatus == 0, "a reader failed with \(reader.terminationStatus)")
      }

      let log = try Self.captureLog(from: logStart, name: "stream6-log.txt")
      let served = Self.count("served a streamed range identifier=\(file.identifier)", in: log)
      let whole = Self.count("downloaded a whole file identifier=\(file.identifier)", in: log)
      let materializationFailures = Self.count("materializationFailed", in: log)
      let path =
        whole > 0
        ? (materializationFailures > 0 ? "materializationFailed + fetchContents" : "fetchContents")
        : served > 0 ? "fetchPartialContents" : "no extension call"
      print(
        "STREAM-6: path taken \(path) for \(file.identifier): partial \(served), "
          + "whole \(whole), materializationFailed \(materializationFailures)"
      )
      #expect(
        served + whole > 0,
        "no extension call served the fresh file's readers"
      )

      #expect(
        FileManager.default.contents(atPath: firstOutput.path) ?? Data()
          == (try Self.slice(of: file.source, skipMiB: 1, countMiB: 4)),
        "the first reader's bytes are not the file's"
      )
      #expect(
        FileManager.default.contents(atPath: secondOutput.path) ?? Data()
          == (try Self.slice(of: file.source, skipMiB: 60, countMiB: 4)),
        "the second reader's bytes are not the file's"
      )
      print("STREAM-6: downloaded=\(try app.evaluate(path: file.url).isDownloaded)")
    }
  }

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
      let rowGone = try await Self.waitForRowToGo(
        app, account: email, name: name, timeout: 90)
      #expect(rowGone, "the Streaming row stayed 90 seconds after the last call")
      let after = try app.transfers(account: email).snapshot
      #expect(
        after.history.contains { $0.direction == .stream } == false,
        "the Streaming row left a history entry"
      )

      // mpv plays a fresh sample video. Remove Download on the 602 MB fixture
      // leaves fileproviderd failing requestMaterialization (POSIX 22) on this
      // Mac, so the video mpv opens is a new Placeholder instead; its own
      // identifier proves the bytes came through fetchPartialContents.
      let drive = try app.driveFolder(for: email)
      let folderPath = "/Kumo tests/\(run.name)"
      let folder = try driveURL(drive, folderPath)
      let clip = try Data(
        contentsOf: LiveConfig.worktree.appendingPathComponent("TestSamples/clip.mp4"))
      let videoName = "mpv-sample-\(UUID().uuidString.prefix(8)).mp4"
      let videoSource = try app.placeSource(clip, name: videoName)
      _ = try await mega.uploadFile(at: videoSource, named: videoName, in: run.handle)
      let videoPath = "\(folderPath)/\(videoName)"
      let videoURL = folder.appendingPathComponent(videoName)
      let videoRow = try await Self.waitForRow(app, account: email, path: videoPath, timeout: 120)
      try await waitForVisiblePath(videoURL)
      let elapsed = try Self.playWithMPV(url: videoURL)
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

  /// Uploads a fresh file with the runner's own SDK session, so the Drive gets
  /// a Placeholder no earlier run or app upload has materialized a range of.
  private static func slice(of source: URL, skipMiB: Int, countMiB: Int) throws -> Data {
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(skipMiB) << 20)
    return try handle.read(upToCount: countMiB << 20) ?? Data()
  }

  /// The same range read straight from MEGA through the SDK, so a reader's
  /// bytes are checked against MEGA rather than only against each other.
  private static func bytesFromMega(
    _ mega: any MegaProtocol,
    handle: MegaHandle,
    offset: Int64,
    length: Int64
  ) async throws -> Data {
    let collector = MegaBytes()
    try await mega.startStreaming(handle, from: offset, length: length, as: MegaStreamToken()) {
      chunk in
      collector.append(chunk.data)
      return true
    }
    return collector.data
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
}

extension StreamLiveTests {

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

/// Collects one direct SDK streamed read's bytes.
private final class MegaBytes: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = Data()

  func append(_ data: Data) {
    lock.lock()
    stored.append(data)
    lock.unlock()
  }

  var data: Data {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}
