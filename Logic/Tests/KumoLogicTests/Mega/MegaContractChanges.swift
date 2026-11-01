import Foundation
import KumoLogic
import Synchronization
import Testing

extension MegaContract {
  /// A second client writes a file, renames it, moves it and removes it; the
  /// watching client must receive each change with the same handle.
  public static func changeFeedReportsAddsRenamesMovesAndRemovals(
    _ context: MegaContractContext
  ) async {
    var writer: (any MegaProtocol)?
    var watcher: (any MegaProtocol)?
    do {
      let writing = try await context.makeMega()
      writer = writing
      _ = try await writing.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await writing.fetchNodes { _ in }
      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)

      let watching = try await context.makeMega()
      watcher = watching
      _ = try await watching.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await watching.fetchNodes { _ in }
      let recorder = MegaChangeRecorder()
      watching.observeNodeChanges { batch in
        recorder.record(batch)
      }

      let local = try writeChangeFile()
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }

      try await MegaTestRun.withRun(
        writing,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "feed")
      ) { run in
        try await exerciseChanges(writing, recorder: recorder, local: local, run: run)
      }
    } catch {
      Issue.record("change-feed scenario failed: \(error)")
    }
    try? await watcher?.logout()
    try? await writer?.logout()
  }

  static func exerciseChanges(
    _ writing: any MegaProtocol,
    recorder: MegaChangeRecorder,
    local: URL,
    run: MegaNode
  ) async throws {
    let folder = try await writing.createFolder(named: "moved here", in: run.handle)
    let added = try await writing.uploadFile(
      at: local, named: "change.txt", in: run.handle)
    #expect(added.kind == .file)
    #expect(
      await recorder.wait(for: added.handle) { !$0.isRemoved && $0.node.name == "change.txt" },
      "the watcher saw no add for \(added.handle)")

    let renamed = try await writing.rename(added.handle, to: "renamed.txt")
    #expect(renamed.handle == added.handle, "a rename changed the handle")
    #expect(
      await recorder.wait(for: added.handle) {
        !$0.isRemoved && $0.node.name == "renamed.txt"
      },
      "the watcher saw no rename for \(added.handle)")

    let moved = try await writing.move(added.handle, to: folder.handle)
    #expect(moved.handle == added.handle, "a move changed the handle")
    #expect(
      await recorder.wait(for: added.handle) {
        !$0.isRemoved && $0.node.parent == folder.handle
      },
      "the watcher saw no move for \(added.handle)")

    try await writing.remove(added.handle)
    #expect(
      await recorder.wait(for: added.handle) { $0.isRemoved },
      "the watcher saw no removal for \(added.handle)")
  }

  static func writeChangeFile() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-feed-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("change.txt")
    try Data("a change made elsewhere".utf8).write(to: url)
    return url
  }
}

/// Collects change batches from a second client's feed and waits for one that
/// names a handle, so a scenario can poll real MEGA without a fixed sleep.
final class MegaChangeRecorder: @unchecked Sendable {
  private struct State {
    var changes: [MegaNodeChange] = []
    var batches: [[MegaNodeChange]] = []
  }

  private let state = Mutex(State())

  func record(_ batch: MegaNodeChangeBatch) {
    state.withLock { state in
      state.changes.append(contentsOf: batch.changes)
      state.batches.append(batch.changes)
    }
  }

  func reset() {
    state.withLock { state in
      state.changes.removeAll()
      state.batches.removeAll()
    }
  }

  func wait(
    for handle: MegaHandle,
    timeout: TimeInterval = 30,
    where predicate: (MegaNodeChange) -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let found = state.withLock { state in
        state.changes.contains { $0.node.handle == handle && predicate($0) }
      }
      if found {
        return true
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }

  /// Waits until one callback carries a batch whose changes satisfy `predicate`.
  func waitForBatch(
    timeout: TimeInterval = 30,
    where predicate: ([MegaNodeChange]) -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let found = state.withLock { state in
        state.batches.contains(where: predicate)
      }
      if found {
        return true
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }
}
