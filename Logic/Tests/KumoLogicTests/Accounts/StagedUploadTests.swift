import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// UPLOAD-19: a content edit uploads to the Account's staging folder, and no
/// staged node ever becomes an item or a journal entry. Starting an Account
/// cleans up the staged nodes no edit can claim any more.
@Suite("Staged uploads")
struct StagedUploadTests {
  @Test("UPLOAD-19: a staged node, its copy and its delete write nothing and request no download")
  func stagedNodesStayOutOfTheStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staging = try #require(try context.reader.stagingHandle())
    let anchorBefore = try context.reader.anchor()

    harness.server.uploads.holdNextUpload()
    let staged = try stageUpload(Data("a staged edit".utf8), for: original.identifier, in: harness)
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
    #expect(await harness.server.uploads.waitUntilUploadHeld())
    try await Task.sleep(for: .milliseconds(50))

    // The staged upload's own feed change is in MEGA's tree; the store and the
    // journal never see it.
    #expect(try context.reader.item(named: "Kumo Staging", parent: nil) == nil)
    let all = try context.reader.allItems(after: nil, limit: 1_000).items
    #expect(!all.contains { $0.name.contains(".kumo-staging") }, "a staged node became a row")
    #expect(try context.reader.anchor() == anchorBefore, "the staged echo took a sequence")
    #expect(harness.manager.downloadRequests.isEmpty)
    let stagingChildren = try await uploadSecondClient(harness).children(of: staging)
    #expect(stagingChildren.count == 1, "the clone did not land in the staging folder")

    harness.server.uploads.releaseUploads()
    let row = try await call.value
    let afterCommit = try context.reader.anchor()
    try await Task.sleep(for: .milliseconds(50))

    // The copy's own feed report is held, and the staged node's delete is
    // inside the staging folder, so neither writes anything.
    #expect(try context.reader.anchor() == afterCommit, "the copy or the delete wrote a row")
    #expect(afterCommit.sequence == anchorBefore.sequence + 1, "the save took more than one entry")
    #expect(try context.reader.item(named: "Kumo Staging", parent: nil) == nil)
    #expect(try await uploadSecondClient(harness).children(of: staging).isEmpty)
    #expect(row.name == original.name)
    #expect(!row.conflictedCopy)
  }

  @Test("UPLOAD-19: a user folder named Kumo Staging is not adopted and its files survive cleanup")
  func aUserStagingFolderIsNotAdopted() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email, password: MegaFixtures.fakePassword)
    try await client.fetchNodes { _ in
      // The setup does not need fetch progress.
    }
    let root = try await client.rootNode()
    let userFolder = try await client.createFolder(
      named: AccountStaging.folderName, in: root.handle)
    let notesURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-user-\(UUID().uuidString).txt")
    try Data("a user's file".utf8).write(to: notesURL)
    defer { try? FileManager.default.removeItem(at: notesURL) }
    let notes = try await client.uploadFile(
      at: notesURL, named: "notes.txt", in: userFolder.handle)
    try? await client.logout()

    let context = try await signInForUploads(harness)
    let staging = try #require(try context.reader.stagingHandle())
    #expect(staging != userFolder.handle, "the user's folder was adopted as staging")
    let located = try await uploadSecondClient(harness)
    let stagingName = try await located.node(staging).name
    #expect(
      stagingName.hasPrefix(AccountStaging.folderName + " "),
      "the new staging folder has no reserved name")

    await harness.engine.cleanupStaging()
    #expect(try await exists(located, notes.handle), "cleanup deleted the user's file")
  }

  @Test("UPLOAD-19: cleanup deletes committed, superseded and old unrecorded staged nodes")
  func cleanupDeletesOnlyWhatNoEditCanClaim() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staging = try #require(try context.reader.stagingHandle())
    let client = try await uploadSecondClient(harness)
    let writer = try ItemStoreWriter(
      url: harness.engine.storeURL(for: context.record.domainIdentifier))

    let committed = try await stagedNode(client, name: "committed.kumo-staging", in: staging)
    try writer.beginStagedEdit(
      StagedEdit(
        identifier: original.identifier, name: committed.name,
        stamp: UploadStamp(size: 1, modifiedMilliseconds: nil),
        createdAt: harness.clock.now
      ).with(stagedHandle: committed.handle).committedEdit)
    let superseded = try await stagedNode(client, name: "old.kumo-staging", in: staging)
    try writer.beginStagedEdit(
      StagedEdit(
        identifier: original.identifier, name: superseded.name,
        stamp: UploadStamp(size: 2, modifiedMilliseconds: nil),
        createdAt: harness.clock.now.addingTimeInterval(-60)
      ).with(stagedHandle: superseded.handle))
    try writer.beginStagedEdit(
      StagedEdit(
        identifier: original.identifier, name: "new.kumo-staging",
        stamp: UploadStamp(size: 3, modifiedMilliseconds: nil),
        createdAt: harness.clock.now))
    let unrecorded = try await stagedNode(client, name: "orphan.kumo-staging", in: staging)

    await harness.engine.cleanupStaging()

    #expect(try await gone(client, committed.handle), "the committed node stayed")
    #expect(try await gone(client, superseded.handle), "the superseded node stayed")
    #expect(try await gone(client, unrecorded.handle), "the orphan stayed")
    let names = Set(try context.reader.stagedEdits().map(\.name))
    #expect(!names.contains(committed.name))
    #expect(!names.contains(superseded.name))
    #expect(names.contains("new.kumo-staging"), "the uncommitted record was dropped")
    try? await client.logout()
  }

  @Test("UPLOAD-19: an unrecorded staged node younger than 24 hours stays")
  func aYoungOrphanStays() async throws {
    let clock = ManualKumoClock(now: Date())
    let harness = try makeHarness(clock: clock)
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let staging = try #require(try context.reader.stagingHandle())
    let client = try await uploadSecondClient(harness)
    let young = try await stagedNode(client, name: "young.kumo-staging", in: staging)

    await harness.engine.cleanupStaging()
    #expect(try await exists(client, young.handle), "a young orphan was deleted")

    clock.advance(by: 25 * 60 * 60)
    await harness.engine.cleanupStaging()
    #expect(try await gone(client, young.handle), "an old orphan stayed")
    try? await client.logout()
  }

  @Test("UPLOAD-19: a resumed staged upload is claimed by the retry without uploading again")
  func aResumedStagedUploadIsClaimed() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let staging = try #require(try context.reader.stagingHandle())
    let contents = Data("an edit the SDK was still sending".utf8)
    let staged = try stageUpload(contents, for: original.identifier, in: harness)
    let stamp = try uploadStamp(staged)
    let stagedName = "resumed.kumo-staging"
    try ItemStoreWriter(url: harness.engine.storeURL(for: context.record.domainIdentifier))
      .beginStagedEdit(
        StagedEdit(
          identifier: original.identifier, name: stagedName, stamp: stamp,
          createdAt: harness.clock.now))
    _ = try ItemStoreWriter(url: harness.engine.storeURL(for: context.record.domainIdentifier))
      .beginUpload(
        identifier: original.identifier, templateIdentifier: nil,
        parent: original.parent, name: original.name, kind: .file,
        stamp: stamp, now: harness.clock.now)
    harness.server.startResumedUpload(
      path: staged, name: stagedName, parent: staging,
      total: Int64(contents.count), transferred: 9, announce: true)

    let restarted = try makeHarness(
      directory: harness.directory,
      domainIdentifier: harness.engine.domainIdentifier,
      options: HarnessOptions(
        server: harness.server, sessions: harness.sessions, manager: harness.manager))
    try await restarted.engine.resume(context.record)
    #expect(await waitForResumedRun(restarted, item: original.identifier))

    let retry = Task {
      try await restarted.engine.upload(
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
    try await Task.sleep(for: .milliseconds(100))
    #expect(
      harness.server.uploads.uploadRequests(named: stagedName) == 0,
      "the retry started a second staged upload")
    let node = try harness.server.createNodeForResumedUpload(
      path: staged, name: stagedName, in: staging)
    harness.server.finishResumedUpload(path: staged, node: node)

    let row = try await retry.value
    #expect(row.identifier == original.identifier)
    #expect(row.handle != node.handle, "the row kept the staged node")
    #expect(row.name == original.name)
    let reader = ItemStoreReader(
      url: restarted.engine.storeURL(for: context.record.domainIdentifier))
    let children = try await uploadSecondClient(harness).children(of: staging)
    #expect(children.isEmpty, "the staged node was not deleted")
    #expect(try reader.stagedEdits().isEmpty, "the staged record stayed")
  }

  @Test("UPLOAD-19: a renamed staging folder is reused and a deleted one is recreated")
  func theStagingFolderIsRepaired() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let original = try #require(try context.reader.item(at: ["Documents", "budget.csv"]))
    let root = try #require(try context.reader.rootHandle())
    let client = try await uploadSecondClient(harness)
    let first = try #require(try context.reader.stagingHandle())

    _ = try await client.rename(first, to: "Kumo Staging Renamed")
    _ = try await save(harness, item: original, contents: "after the rename")
    #expect(try context.reader.stagingHandle() == first, "a rename replaced the handle")
    #expect(
      try context.reader.item(named: "Kumo Staging Renamed", parent: nil) == nil,
      "the renamed staging folder became a row")

    try await client.remove(first)
    _ = try await save(harness, item: original, contents: "after the delete")
    let second = try #require(try context.reader.stagingHandle())
    #expect(second != first, "a deleted folder kept its handle")
    let folders = try await client.children(of: root).filter {
      $0.kind == .folder && $0.name == AccountStaging.folderName
    }
    #expect(folders.map(\.handle) == [second], "the staging folder was not recreated")
    #expect(
      try context.reader.item(named: AccountStaging.folderName, parent: nil) == nil,
      "the recreated staging folder became a row")
    try? await client.logout()
  }
}

extension StagedUploadTests {
  func stagedNode(
    _ client: FakeMega,
    name: String,
    in staging: MegaHandle
  ) async throws -> MegaNode {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-staged-\(UUID().uuidString)")
    try Data("a staged node".utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await client.uploadFile(at: url, named: name, in: staging)
  }

  func save(_ harness: Harness, item: StoredItem, contents: String) async throws -> StoredItem {
    let staged = try stageUpload(Data(contents.utf8), for: item.identifier, in: harness)
    return try await harness.engine.upload(
      item: item.identifier,
      template: nil,
      parent: item.parent,
      name: item.name,
      kind: .file,
      stagedPath: staged,
      baseVersion: SocketItemVersion(
        content: Data(item.handle.hex.utf8), metadata: Data("m".utf8)))
  }

  func exists(_ client: FakeMega, _ handle: MegaHandle) async throws -> Bool {
    (try? await client.node(handle)) != nil
  }

  func gone(_ client: FakeMega, _ handle: MegaHandle) async throws -> Bool {
    do {
      _ = try await client.node(handle)
      return false
    } catch {
      return true
    }
  }
}
