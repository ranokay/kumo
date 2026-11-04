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
      try await writing.fetchNodes { _ in
        // The scenario does not need fetch progress.
      }
      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)

      let watching = try await context.makeMega()
      watcher = watching
      _ = try await watching.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await watching.fetchNodes { _ in
        // The scenario does not need fetch progress.
      }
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

  /// MEGA-17, MEGA-18: a rename and a move keep the node's handle, and the
  /// Rubbish Bin is the second root the Drive's Trash names (ADR-0005).
  public static func renamesAndMovesKeepTheHandle(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not progress.
      }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      let local = try writeChangeFile(named: "renamed.txt")
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "rename")
      ) { run in
        let folder = try await mega.createFolder(named: "moved here", in: run.handle)
        let added = try await mega.uploadFile(at: local, named: "renamed.txt", in: run.handle)

        let renamed = try await mega.rename(added.handle, to: "invoice.txt")
        #expect(renamed.handle == added.handle, "a rename changed the handle")
        #expect(renamed.name == "invoice.txt")
        #expect(renamed.parent == run.handle)
        let reread = try await mega.node(added.handle)
        #expect(reread.name == "invoice.txt")

        let moved = try await mega.move(added.handle, to: folder.handle)
        #expect(moved.handle == added.handle, "a move changed the handle")
        #expect(moved.parent == folder.handle)
        #expect(moved.name == "invoice.txt")
        let afterMove = try await mega.node(added.handle)
        #expect(afterMove.parent == folder.handle)

        try await mega.remove(added.handle)
      }
    }
  }

  public static func theRubbishBinIsTheTrash(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not progress.
      }
      let bin = try await mega.rubbishNode()
      #expect(bin == context.fixture.rubbishNode, "the Rubbish Bin differs from the fixture")
      #expect(bin.kind == .folder)
      #expect(bin.parent == nil)

      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      let local = try writeChangeFile(named: "trashed.txt")
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "trash")
      ) { run in
        let file = try await mega.uploadFile(at: local, named: "trashed.txt", in: run.handle)

        let trashed = try await mega.move(file.handle, to: bin.handle)
        #expect(trashed.handle == file.handle, "trashing changed the handle")
        #expect(trashed.parent == bin.handle)
        let inBin = try await mega.children(of: bin.handle)
        let containsFile = inBin.contains { $0.handle == file.handle }
        #expect(containsFile)

        let restored = try await mega.move(file.handle, to: run.handle)
        #expect(restored.parent == run.handle)
        #expect(restored.handle == file.handle)
        let afterRestore = try await mega.children(of: bin.handle)
        let stillInBin = afterRestore.contains { $0.handle == file.handle }
        #expect(!stillInBin)

        try await mega.remove(file.handle)
      }
    }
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

  /// Runs a scenario with a writing client and a watching client, both signed
  /// in and fetched, inside a fresh run folder. The watcher records every node
  /// event; both clients log out on every path.
  private static func withWriterAndWatcher<T>(
    _ context: MegaContractContext,
    suffix: String,
    _ body: (any MegaProtocol, any MegaProtocol, MegaChangeRecorder, MegaNode) async throws -> T
  ) async throws -> T {
    let writing = try await context.makeMega()
    let watching = try await context.makeMega()
    do {
      _ = try await writing.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await writing.fetchNodes { _ in
        // The scenario does not need fetch progress.
      }
      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)
      _ = try await watching.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await watching.fetchNodes { _ in
        // The scenario does not need fetch progress.
      }
      let recorder = MegaChangeRecorder()
      watching.observeNodeEvents { recorder.record($0) }
      let value = try await MegaTestRun.withRun(
        writing,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: suffix)
      ) { run in
        try await body(writing, watching, recorder, run)
      }
      try? await watching.logout()
      try? await writing.logout()
      return value
    } catch {
      try? await watching.logout()
      try? await writing.logout()
      throw error
    }
  }

  /// FEED-2 at the protocol seam: a catch-up completes only when MEGA's
  /// pending action packets are in the tree and in the watcher's feed.
  public static func catchUpBringsInChanges(_ context: MegaContractContext) async {
    do {
      try await withWriterAndWatcher(context, suffix: "catchup") {
        writing, watching, recorder, run in
        let local = try writeChangeFile(named: "caught-up.txt")
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let added = try await writing.uploadFile(
          at: local, named: "caught-up.txt", in: run.handle)

        try await watching.catchup()

        let read = try await watching.node(added.handle)
        #expect(read.name == "caught-up.txt", "catch-up left the tree stale")
        #expect(
          await recorder.wait(
            for: added.handle,
            where: { !$0.isRemoved && $0.node.name == "caught-up.txt" }
          ),
          "catch-up completed before the change reached the feed")
      }
    } catch {
      Issue.record("catch-up scenario failed: \(error)")
    }
  }

  /// FEED-3 at the protocol seam: a reload asks for the whole tree again and
  /// ends with the `NULL` batch the engine reconciles.
  public static func reloadRereadsTheTree(_ context: MegaContractContext) async {
    do {
      try await withWriterAndWatcher(context, suffix: "reload") {
        writing, watching, recorder, run in
        let local = try writeChangeFile(named: "reloaded.txt")
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let added = try await writing.uploadFile(
          at: local, named: "reloaded.txt", in: run.handle)
        recorder.reset()

        try await watching.reload()

        #expect(
          await recorder.waitForBatchEnd(timeout: 90),
          "the reload never reported its NULL batch")
        let read = try await watching.node(added.handle)
        #expect(read.name == "reloaded.txt", "the reloaded tree is missing the file")
      }
    } catch {
      Issue.record("reload scenario failed: \(error)")
    }
  }

  static func writeChangeFile(named name: String = "change.txt") throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-feed-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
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
    var reloads = 0
    var batchEnds = 0
  }

  private let state = Mutex(State())

  func record(_ event: MegaNodeEvent) {
    switch event {
    case .changes(let batch):
      record(batch)
    case .reloading:
      state.withLock { $0.reloads += 1 }
    case .batchEnded:
      state.withLock { $0.batchEnds += 1 }
    }
  }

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
      state.reloads = 0
      state.batchEnds = 0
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

  /// Waits for the `NULL` batch a reload reports.
  func waitForBatchEnd(timeout: TimeInterval = 60) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if state.withLock({ $0.batchEnds > 0 }) {
        return true
      }
      try? await Task.sleep(for: .milliseconds(100))
    }
    return false
  }
}
