import Foundation
import KumoMegaFake
import Synchronization
import Testing

@testable import KumoLogic

/// ADR-0005's conflict path: a save whose base is no longer MEGA's current
/// content version stages its clone, checks again, and commits by copying the
/// staged node into the item's folder as the Conflicted copy (ADR-0012).
@Suite("Conflicted copies")
struct ConflictedCopyTests {
  @Test(
    "CONF-1: content edited on both sides keeps the Mac's edit as the copy and MEGA's beside it")
  func contentEditedOnBothSides() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let anchorBefore = try context.reader.anchor()

    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)

    #expect(row.identifier == original.identifier, "the copy changed the identifier")
    #expect(row.conflictedCopy, "the copy did not take the Conflicted-copy flag")
    let stamp = ConflictedCopyName.timestamp(harness.clock.now, timeZone: .current)
    #expect(
      row.name == ConflictedCopyName.name(original: "budget.csv", stamp: stamp),
      "the copy is named \(row.name)")
    #expect(row.handle != original.handle && row.handle != cloud.handle)

    // The copy is a new file with no Version chain, in the cloud version's
    // folder; the cloud version keeps its node and the original name.
    let copyNode = try await client.node(row.handle)
    #expect(copyNode.parent == context.documents.handle)
    let cloudNode = try await client.node(cloud.handle)
    #expect(cloudNode.parent == context.documents.handle)
    #expect(cloudNode.name == "budget.csv")
    let children = try await client.children(of: context.documents.handle)
    #expect(children.contains { $0.handle == copyNode.handle && $0.name == row.name })
    #expect(children.contains { $0.handle == cloudNode.handle })
    #expect(
      !children.contains { $0.parent == row.handle },
      "the copy already holds a Version")

    // The cloud version's row waits for the copy's rename (UPLOAD-7).
    #expect(try context.reader.item(handle: cloud.handle) == nil, "the cloud row appeared early")
    #expect(harness.manager.downloadRequests.isEmpty)

    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: row, cloud: cloudNode, name: row.name)
    #expect(published.identifier != row.identifier)
    #expect(published.handle == cloudNode.handle)
    #expect(published.name == "budget.csv")
    #expect(published.conflictedCopy == false)
    #expect(
      await waitForDownload(harness.manager, published.identifier.hex),
      "the cloud version's download was not requested")

    // The journal holds the copy first, then the cloud version.
    let page = try context.reader.changes(
      after: anchorBefore, current: try context.reader.anchor(), limit: 50)
    let sequences = page.items.map { ($0.identifier, $0.sequence) }
    let copySequence = try #require(sequences.first { $0.0 == row.identifier }?.1)
    let cloudSequence = try #require(sequences.first { $0.0 == published.identifier }?.1)
    #expect(copySequence < cloudSequence, "the cloud row was journaled before the rename")

    // Each Conflicted copy reaches the notifier under the conflicts-and-errors
    // switch: the status model writes the entry and posts when the switch is on.
    let poster = RecordingPoster()
    let centre = NotificationCentre(
      log: NotificationLog(), poster: poster,
      settings: { NotificationSettings(conflictsAndErrors: true) }
    )
    await centre.notify(
      .conflictedCopy(
        account: harness.fixture.account.email, name: row.name, date: harness.clock.now))
    #expect(centre.recorded.map(\.kind) == [.conflictedCopy])
    #expect(centre.recorded.first?.text.contains(row.name) == true)
    #expect(poster.posted.count == 1, "the conflicts-and-errors switch did not post")
    try? await client.logout()
  }

  @Test("CONF-1: the app posts the copy's notification through its notifier")
  func theCopyPostsANotification() async throws {
    let notifier = RecordingNotifier()
    let harness = try makeHarness(options: HarnessOptions(notifier: notifier))
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)

    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)

    let event = try #require(
      await waitForConflictEvent(notifier, timeout: 3),
      "the engine sent no Conflicted copy event")
    guard case .conflictedCopy(let account, let name, _) = event else {
      Issue.record("the engine sent another event")
      return
    }
    #expect(name == row.name)
    #expect(account == harness.fixture.account.email)
    try? await client.logout()
  }

  @Test("CONF-4: a rename on one side and an edit on the other both apply")
  func aRenameAndAnEditBothApply() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    // MEGA renames the file; the Mac edits it without renaming.
    _ = try await client.rename(original.handle, to: "renamed.csv")
    try await waitForName(context.reader, original.identifier, "renamed.csv")

    let row = try await save(
      harness, item: original, name: "renamed.csv", contents: "the Mac's edit",
      base: original.handle)

    #expect(!row.conflictedCopy, "a rename and an edit made a conflict")
    #expect(row.name == "renamed.csv", "MEGA's rename was lost")
    #expect(row.identifier == original.identifier)
    let versioned = try await client.node(row.handle)
    #expect(versioned.name == "renamed.csv")
    try? await client.logout()
  }

  @Test("CONF-4: MEGA's edit with a Mac rename keeps the Mac's name on the copy")
  func aMacRenameWithAConflictingEdit() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)

    let staged = try stageUpload(
      Data("the Mac's rename and edit".utf8), for: original.identifier, in: harness)
    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: "renamed-by-the-mac.csv",
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
    )

    #expect(row.conflictedCopy)
    let stamp = ConflictedCopyName.timestamp(harness.clock.now, timeZone: .current)
    #expect(
      row.name == ConflictedCopyName.name(original: "renamed-by-the-mac.csv", stamp: stamp),
      "the copy ignored the Mac's rename: \(row.name)")
    // The cloud version keeps MEGA's name and is published under it.
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: row, cloud: cloud, name: row.name)
    #expect(published.name == "budget.csv")
    try? await client.logout()
  }

  @Test("CONF-3: a local file with the current version's fingerprint is not a conflict")
  func aMatchingFingerprintIsNotAConflict() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)

    // The Mac saves the same bytes with MEGA's modification time, so the
    // fingerprints match: in sync, not a conflict.
    let staged = try stageUpload(Data("MEGA's edit".utf8), for: original.identifier, in: harness)
    if let modified = try await client.node(cloud.handle).modificationDate {
      try FileManager.default.setAttributes(
        [.modificationDate: modified], ofItemAtPath: staged.path)
    }
    let row = try await harness.engine.upload(
      item: original.identifier,
      template: nil,
      parent: original.parent,
      name: original.name,
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
    )

    #expect(!row.conflictedCopy, "a matching fingerprint became a conflict")
    #expect(row.handle == cloud.handle, "the cloud version was not kept")
    let children = try await client.children(of: context.documents.handle)
    #expect(children.count { $0.name == "budget.csv" } == 1)
    try? await client.logout()
  }

  @Test("CONF-2: an edit made on MEGA while the staged upload is held is caught before the copy")
  func anEditDuringTheHeldUpload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let stopPoints = await harness.engine.debugStopPoints
    try await harness.engine.armStopPoint(DebugStopPoints.uploadCommit)

    let staged = try stageUpload(
      Data("the Mac's long edit".utf8), for: original.identifier, in: harness)
    let call = Task {
      try await harness.engine.upload(
        item: original.identifier,
        template: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }
    #expect(
      await harness.engine.waitForStopPoint(DebugStopPoints.uploadCommit, timeout: 5),
      "the staged upload never reached the commit point")
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    await harness.engine.releaseStopPoint(DebugStopPoints.uploadCommit)
    _ = stopPoints

    let row = try await call.value
    #expect(row.conflictedCopy, "the edit made while held was not a conflict")
    #expect(row.name.contains(ConflictedCopyName.marker))
    #expect(row.handle != cloud.handle)
    try? await client.logout()
  }

  @Test("a failed copy keeps the Mac's name and publishes the cloud version only after the retry")
  func aFailedCopyKeepsTheName() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    harness.server.failNextCopy()

    let staged = try stageUpload(Data("the Mac's edit".utf8), for: original.identifier, in: harness)
    let call = Task {
      try await harness.engine.upload(
        item: original.identifier,
        template: nil,
        parent: original.parent,
        name: original.name,
        kind: .file,
        stagedPath: staged,
        baseVersion: SocketItemVersion(
          content: Data(original.handle.hex.utf8), metadata: Data("m".utf8))
      )
    }
    var failed: (any Error)?
    do { _ = try await call.value } catch { failed = error }
    #expect(failed != nil, "the failed copy completed the call")
    let current = try #require(try context.reader.item(original.identifier))
    #expect(current.name == original.name, "the failed copy renamed the item")
    #expect(current.handle == cloud.handle, "the failed copy moved the row")
    #expect(try context.reader.item(handle: cloud.handle) != nil)

    // The retry claims the staged node and commits the copy, then publishes.
    let row = try await save(
      harness, item: current, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)
    let published = try await publishCloudVersion(
      harness, manager: harness.manager, item: row, cloud: cloud, name: row.name)
    #expect(published.handle == cloud.handle)
    try? await client.logout()
  }

  @Test("a full fetch and a reload keep the Conflicted-copy flag")
  func theFlagSurvivesAFullFetchAndAReload() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let client = try await uploadSecondClient(harness)
    let cloud = try await uploadVersion(
      client, name: "budget.csv", in: context.documents.handle, contents: "MEGA's edit")
    try await waitForHandle(context.reader, original.identifier, cloud.handle)
    let row = try await save(
      harness, item: original, name: original.name, contents: "the Mac's edit",
      base: original.handle)
    #expect(row.conflictedCopy)

    try await harness.engine.forceReload()
    #expect(
      try context.reader.item(row.identifier)?.conflictedCopy == true,
      "the reload dropped the Conflicted-copy flag")

    // A full fetch rebuilds every row by handle; the mark travels with it.
    let writer = try ItemStoreWriter(
      url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    let nodes = try await allNodes(client, root: harness.fixture.rootHandle)
    let rubbish = try await client.rubbishNode()
    let staging = try context.reader.stagingHandle()
    try writer.writeFullDrive(
      root: harness.fixture.rootHandle, trashRoot: rubbish.handle, items: nodes,
      staging: staging)
    #expect(
      try context.reader.item(handle: row.handle)?.conflictedCopy == true,
      "the full fetch dropped the Conflicted-copy flag")
    try? await client.logout()
  }
}

extension ConflictedCopyTests {
  func uploadVersion(
    _ client: FakeMega,
    name: String,
    in folder: MegaHandle,
    contents: String
  ) async throws -> MegaNode {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-conflict-\(UUID().uuidString)")
    try Data(contents.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await client.uploadFile(at: url, named: name, in: folder)
  }

  func save(
    _ harness: Harness,
    item: StoredItem,
    name: String,
    contents: String,
    base: MegaHandle?
  ) async throws -> StoredItem {
    let staged = try stageUpload(Data(contents.utf8), for: item.identifier, in: harness)
    return try await harness.engine.upload(
      item: item.identifier,
      template: nil,
      parent: item.parent,
      name: name,
      kind: .file,
      stagedPath: staged,
      baseVersion: base.map {
        SocketItemVersion(content: Data($0.hex.utf8), metadata: Data("m".utf8))
      }
    )
  }

  /// The local file no longer holds the cloud version's name, as Finder's
  /// rename leaves it, and the clock moves past the publication's next poll.
  func publishCloudVersion(
    _ harness: Harness,
    manager: RecordingFileProviderManager,
    item: StoredItem,
    cloud: MegaNode,
    name: String
  ) async throws -> StoredItem {
    manager.setLocalName(name, forItem: item.identifier.hex)
    let reader = ItemStoreReader(
      url: harness.engine.storeURL(for: harness.engine.domainIdentifier))
    // The publication may start before or after the name is set; move the
    // clock past whichever poll it is on and watch for the row.
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      harness.clock.advance(by: 0.1)
      if let row = try? reader.item(handle: cloud.handle) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    throw LiveFailureForTests.cloudVersionMissing
  }

  func waitForDownload(
    _ manager: RecordingFileProviderManager,
    _ identifier: String
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
      if manager.downloadRequests == [identifier] {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return manager.downloadRequests == [identifier]
  }

  func waitForRow(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    where predicate: (StoredItem) -> Bool,
    timeout: TimeInterval = 5
  ) async -> StoredItem? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? reader.item(identifier), predicate(row) {
        return row
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }

  func waitForHandle(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    _ handle: MegaHandle
  ) async throws {
    let row = try #require(
      await waitForRow(reader, identifier, where: { $0.handle == handle }),
      "the store never applied the other writer's version")
    #expect(row.handle == handle)
  }

  func waitForName(
    _ reader: ItemStoreReader,
    _ identifier: ItemIdentifier,
    _ name: String
  ) async throws {
    _ = try #require(
      await waitForRow(reader, identifier, where: { $0.name == name }),
      "the store never applied the other writer's rename")
  }

  func waitForConflictEvent(
    _ notifier: RecordingNotifier,
    timeout: TimeInterval
  ) async -> NotificationEvent? {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let event = notifier.events.first(where: {
        if case .conflictedCopy = $0 { return true }
        return false
      }) {
        return event
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return nil
  }

  func allNodes(_ client: FakeMega, root: MegaHandle) async throws -> [MegaNode] {
    var nodes: [MegaNode] = []
    var folders: [MegaHandle] = [root]
    var seen: Set<MegaHandle> = [root]
    while let folder = folders.popLast() {
      for child in try await client.children(of: folder) where seen.insert(child.handle).inserted {
        nodes.append(child)
        if child.kind == .folder {
          folders.append(child.handle)
        }
      }
    }
    return nodes
  }
}

enum LiveFailureForTests: Error {
  case cloudVersionMissing
}

/// Records the macOS posts the notification centre decides on.
final class RecordingPoster: NotificationPosting, @unchecked Sendable {
  private let entries = Mutex<[PostedNotification]>([])

  var posted: [PostedNotification] {
    entries.withLock { $0 }
  }

  // The poster is synchronous in memory; the protocol is async.
  // swiftlint:disable:next async_without_await
  func post(_ notification: PostedNotification) async {
    entries.withLock { $0.append(notification) }
  }
}
