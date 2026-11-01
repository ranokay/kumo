import Foundation
import KumoLogic
import Synchronization

/// MEASURE-1: how often MEGA delivers a new Version's two halves more than a
/// second apart. A writer makes 20 Versions with versioning on and 20 with it
/// off against one test Account; a watcher timestamps every `onNodesUpdate`
/// callback. The account's versioning setting is restored at the end.
enum VersionBatches {
  static let uploadsPerSetting = 20
  static let service = ProcessInfo.processInfo.environment["KUMO_MEASURE_ACCOUNT"]
    ?? "kumo-test-mega"

  static func run() async throws {
    let account = try TestAccountKeychain.read(service: service)
    let cache = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-version-batches-\(UUID().uuidString)", isDirectory: true)
    let local = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-version-files-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: cache)
      try? FileManager.default.removeItem(at: local)
    }

    let writerCache = cache.appendingPathComponent("writer-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: writerCache, withIntermediateDirectories: true)
    let writer = MegaSDKAdapter(cacheDirectory: writerCache)
    var watcher: MegaSDKAdapter?
    let log = BatchLog()
    var original: Bool?
    var runFolder: MegaNode?
    var failure: (any Error)?
    var restoreFailure: (any Error)?
    do {
      _ = try await writer.signIn(email: account.email, password: account.password)
      try await writer.fetchNodes { _ in }
      let watcherCache = cache.appendingPathComponent(
        "watcher-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(
        at: watcherCache, withIntermediateDirectories: true)
      let watching = MegaSDKAdapter(cacheDirectory: watcherCache)
      watcher = watching
      _ = try await watching.signIn(email: account.email, password: account.password)
      try await watching.fetchNodes { _ in }
      watching.observeNodeChanges { log.record($0) }

      original = try await writer.fileVersioning()
      let root = try await writer.rootNode()
      let tests = try await testsFolder(writer, root: root)
      let folder = try await writer.createFolder(named: runName(), in: tests.handle)
      runFolder = folder
      try await measure(writer, log: log, local: local, run: folder)
    } catch {
      failure = error
    }
    if let original {
      do {
        try await writer.setFileVersioning(original)
      } catch {
        restoreFailure = error
      }
    }
    if let runFolder {
      try? await writer.remove(runFolder.handle)
    }
    try? await watcher?.logout()
    try? await writer.logout()
    if let failure, let restoreFailure {
      throw MeasurementFailure.measurementAndRestore(failure, restoreFailure)
    }
    if let failure {
      throw failure
    }
    if let restoreFailure {
      throw MeasurementFailure.restore(restoreFailure)
    }
  }

  static func measure(
    _ writer: MegaSDKAdapter,
    log: BatchLog,
    local: URL,
    run: MegaNode
  ) async throws {
    for versioning in [true, false] {
      try await writer.setFileVersioning(versioning)
      var gaps: [TimeInterval] = []
      for index in 1...uploadsPerSetting {
        let name = "measure-\(versioning ? "on" : "off")-\(index)-\(UUID().uuidString.prefix(6)).txt"
        let url = local.appendingPathComponent(name)
        guard let first = try await upload(writer, "first \(index) \(UUID())", to: url, named: name, in: run) else {
          throw MeasurementFailure.uploadReturnedNoNode
        }
        guard await log.wait(for: first.handle, timeout: 30) else {
          throw MeasurementFailure.missingHalf(first.handle)
        }
        log.reset()

        guard let second = try await upload(writer, "second \(index) \(UUID())", to: url, named: name, in: run) else {
          throw MeasurementFailure.uploadReturnedNoNode
        }
        guard
          let halves = await log.waitForHalves(
            old: first.handle, new: second.handle, versioning: versioning, timeout: 30)
        else {
          throw MeasurementFailure.missingHalf(second.handle)
        }
        let gap = abs(halves.second.timeIntervalSince(halves.first))
        let batches = halves.first == halves.second ? 1 : 2
        gaps.append(gap)
        print(
          String(
            format: "versioning=%@ i=%d batches=%d gap=%.3fs",
            versioning ? "on" : "off", index, batches, gap))
      }
      let split = gaps.filter { $0 > 0 }.count
      let over = gaps.filter { $0 > 1 }.count
      print(
        String(
          format: "summary versioning=%@ uploads=%d split=%d over1s=%d worst=%.3fs",
          versioning ? "on" : "off", gaps.count, split, over, gaps.max() ?? 0))
    }
  }

  static func upload(
    _ writer: MegaSDKAdapter,
    _ contents: String,
    to url: URL,
    named name: String,
    in run: MegaNode
  ) async throws -> MegaNode? {
    try Data(contents.utf8).write(to: url)
    return try await writer.uploadFile(at: url, named: name, in: run.handle)
  }

  static func testsFolder(_ writer: MegaSDKAdapter, root: MegaNode) async throws -> MegaNode {
    let children = try await writer.children(of: root.handle)
    if let existing = children.first(where: { $0.name == "Kumo tests" && $0.kind == .folder }) {
      return existing
    }
    return try await writer.createFolder(named: "Kumo tests", in: root.handle)
  }

  static func runName(at date: Date = Date()) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
    return "\(formatter.string(from: date))-version-batches"
  }
}

enum MeasurementFailure: Error, CustomStringConvertible {
  case uploadReturnedNoNode
  case missingHalf(MegaHandle)
  case restore(any Error)
  case measurementAndRestore(any Error, any Error)

  var description: String {
    switch self {
    case .uploadReturnedNoNode: return "an upload returned no node"
    case .missingHalf(let handle): return "the watcher never saw both halves for \(handle)"
    case .restore(let error):
      return "could not restore the Account's versioning setting: \(error)"
    case .measurementAndRestore(let measurement, let restore):
      return "the measurement failed with \(measurement) and restoring versioning failed with \(restore)"
    }
  }
}

/// Every `onNodesUpdate` callback with the moment the SDK thread delivered it.
final class BatchLog: @unchecked Sendable {
  struct Entry {
    let at: Date
    let changes: [MegaNodeChange]
  }

  private let entries = Mutex<[Entry]>([])

  func record(_ batch: MegaNodeChangeBatch) {
    entries.withLock { $0.append(Entry(at: Date(), changes: batch.changes)) }
  }

  func reset() {
    entries.withLock { $0.removeAll() }
  }





  func wait(for handle: MegaHandle, timeout: TimeInterval) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let seen = entries.withLock { entries in
        entries.contains { entry in
          entry.changes.contains { !$0.isRemoved && $0.node.handle == handle }
        }
      }
      if seen {
        return true
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  /// The first callback that names each half. Both dates are the same when one
  /// callback carried the pair.
  func waitForHalves(
    old: MegaHandle,
    new: MegaHandle,
    versioning: Bool,
    timeout: TimeInterval
  ) async -> (first: Date, second: Date)? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let snapshot = entries.withLock { $0 }
      let oldEntry = snapshot.first { entry in
        entry.changes.contains { change in
          if versioning {
            return !change.isRemoved && change.node.handle == old && change.node.parent == new
          }
          return change.isRemoved && change.node.handle == old
        }
      }
      let newEntry = snapshot.first { entry in
        entry.changes.contains { !$0.isRemoved && $0.node.handle == new }
      }
      if let oldEntry, let newEntry {
        return (oldEntry.at, newEntry.at)
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return nil
  }
}

