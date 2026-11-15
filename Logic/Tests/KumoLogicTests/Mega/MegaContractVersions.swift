import Foundation
import KumoLogic
import Testing

extension MegaContract {
  /// MEGA-22: a file's Versions, current first. Versioning on keeps the earlier
  /// node behind the current one; with versioning off a replacement leaves a
  /// chain of one (ADR-0003, CONF-12).
  public static func versionsAreListedCurrentFirst(_ context: MegaContractContext) async {
    var writer: (any MegaProtocol)?
    var original: Bool?
    do {
      let writing = try await context.makeMega()
      writer = writing
      _ = try await writing.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await writing.fetchNodes { _ in }
      original = try await writing.fileVersioning()
      let local = try writeVersionFile("first")
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)
      try await MegaTestRun.withRun(
        writing,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "list-versions")
      ) { run in
        let name = "versions.txt"
        try await writing.setFileVersioning(true)
        try Data("the first Version".utf8).write(to: local)
        let first = try await writing.uploadFile(at: local, named: name, in: run.handle)
        let single = try await writing.versions(of: first.handle)
        #expect(
          single.count == 1 && single.first?.handle == first.handle,
          "a file with one Version listed \(single.count)")

        try Data("the second Version".utf8).write(to: local)
        let second = try await writing.uploadFile(at: local, named: name, in: run.handle)
        #expect(second.handle != first.handle, "a new Version kept its handle")
        let history = try await writing.versions(of: second.handle)
        #expect(history.first?.handle == second.handle, "the chain does not start at the file")
        #expect(history.contains { $0.handle == first.handle }, "the earlier Version is missing")

        // Versioning off replaces the current node, and MEGA moves the Versions
        // that node already held under the replacement: the replaced node goes
        // and the rest of the chain stays. Measured on both test accounts,
        // 2026-11-15 (`docs/research/mega-node-handles.md`).
        try await writing.setFileVersioning(false)
        try Data("a replacement".utf8).write(to: local)
        let replacement = try await writing.uploadFile(at: local, named: name, in: run.handle)
        let off = try await writing.versions(of: replacement.handle)
        #expect(
          off.map(\.handle) == [replacement.handle, first.handle],
          "versioning off over a chain listed \(off.map(\.handle.hex))")
        await expectError(.nodeNotFound(second.handle)) {
          _ = try await writing.node(second.handle)
        }
      }
    } catch {
      Issue.record("the Versions scenario failed: \(error)")
    }
    if let original, let writer {
      do {
        try await writer.setFileVersioning(original)
        let restored = try await writer.fileVersioning()
        #expect(restored == original, "the Account's versioning setting was not restored")
      } catch {
        Issue.record("restoring the Account's versioning setting failed: \(error)")
      }
    }
    try? await writer?.logout()
  }
}

extension MegaContract {
  /// A new Version made by another writer. With versioning on, MEGA gives the
  /// file a new handle and re-parents the old node under it; with versioning
  /// off, the old node is removed and the new one added in one batch. The
  /// setting is account-wide, so the original comes back on every path
  /// (`docs/research/mega-node-handles.md`).
  public static func newVersionFromElsewhere(_ context: MegaContractContext) async {
    var writer: (any MegaProtocol)?
    var watcher: (any MegaProtocol)?
    var original: Bool?
    do {
      let writing = try await context.makeMega()
      writer = writing
      _ = try await writing.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await writing.fetchNodes { _ in }
      original = try await writing.fileVersioning()

      let watching = try await context.makeMega()
      watcher = watching
      _ = try await watching.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await watching.fetchNodes { _ in }
      let recorder = MegaChangeRecorder()
      watching.observeNodeChanges { recorder.record($0) }

      let local = try writeVersionFile("first")
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }

      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)
      try await MegaTestRun.withRun(
        writing,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "version")
      ) { run in
        try await versioningOn(
          writing, recorder: recorder, local: local, run: run)
        try await versioningOff(
          writing, recorder: recorder, local: local, run: run)
      }
    } catch {
      Issue.record("new-Version scenario failed: \(error)")
    }
    if let original, let writer {
      do {
        try await writer.setFileVersioning(original)
        let restored = try await writer.fileVersioning()
        #expect(restored == original, "the Account's versioning setting was not restored")
      } catch {
        Issue.record("restoring the Account's versioning setting failed: \(error)")
      }
    }
    try? await watcher?.logout()
    try? await writer?.logout()
  }

  /// Versioning on: one item, and the old node's change names the new file as
  /// its parent.
  static func versioningOn(
    _ writing: any MegaProtocol,
    recorder: MegaChangeRecorder,
    local: URL,
    run: MegaNode
  ) async throws {
    try await writing.setFileVersioning(true)
    try Data("version on, first".utf8).write(to: local)
    let name = "version-on.txt"
    let first = try await writing.uploadFile(at: local, named: name, in: run.handle)
    #expect(
      await recorder.wait(for: first.handle) { $0.node.name == name && !$0.isRemoved },
      "the watcher saw no add for the first file")
    recorder.reset()

    try Data("version on, second".utf8).write(to: local)
    let second = try await writing.uploadFile(at: local, named: name, in: run.handle)
    #expect(second.handle != first.handle, "a new Version kept its handle")
    #expect(second.parent == run.handle)
    #expect(
      await recorder.wait(for: second.handle) { !$0.isRemoved },
      "the watcher saw no add for the new Version")
    #expect(
      await recorder.wait(for: first.handle) {
        !$0.isRemoved && $0.node.parent == second.handle
      },
      "the old node's change does not name the new file as its parent")
    let children = try await writing.children(of: run.handle)
    #expect(
      children.contains { $0.handle == second.handle }, "the new Version is not in its folder")
    #expect(
      !children.contains { $0.handle == first.handle },
      "the old Version is still a file in its folder")
  }

  /// Versioning off: the removed old node and the added new node arrive in one
  /// batch, so the item can keep its identifier.
  static func versioningOff(
    _ writing: any MegaProtocol,
    recorder: MegaChangeRecorder,
    local: URL,
    run: MegaNode
  ) async throws {
    try await writing.setFileVersioning(false)
    try Data("version off, first".utf8).write(to: local)
    let name = "version-off.txt"
    let first = try await writing.uploadFile(at: local, named: name, in: run.handle)
    #expect(
      await recorder.wait(for: first.handle) { $0.node.name == name && !$0.isRemoved },
      "the watcher saw no add for the first file")
    recorder.reset()

    try Data("version off, second".utf8).write(to: local)
    let second = try await writing.uploadFile(at: local, named: name, in: run.handle)
    #expect(second.handle != first.handle, "a replacement kept its handle")
    #expect(
      await recorder.waitForBatch { changes in
        changes.contains { $0.node.handle == first.handle && $0.isRemoved }
          && changes.contains {
            $0.node.handle == second.handle && !$0.isRemoved && $0.node.name == name
          }
      },
      "versioning off did not report a removal and an add in one batch")
    await expectError(.nodeNotFound(first.handle)) {
      _ = try await writing.node(first.handle)
    }
  }

  static func writeVersionFile(_ contents: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-version-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("version.txt")
    try Data(contents.utf8).write(to: url)
    return url
  }
}
