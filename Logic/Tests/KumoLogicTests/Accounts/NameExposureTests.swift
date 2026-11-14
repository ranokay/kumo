import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// A save whose name the SDK's lookup would hit on another file in its folder
/// renames its own file on MEGA first (CONF-15). Rows are found by MEGA
/// handle, because a path lookup compares names with Swift's `==`, which treats
/// NFC and NFD spellings as equal.
@Suite("Name exposure")
struct NameExposureTests {
  @Test("CONF-15: a save of the decomposed member renames its file first and leaves its twin alone")
  func aSaveRenamesAnExposedMember() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let decomposed = "cafe\u{0301}-\(suffix).txt"
    let composed = "café-\(suffix).txt"
    let exposed = try await saveExposedMember(
      harness, client, context, decomposed: decomposed, composed: composed)
    let decomposedNode = exposed.decomposedNode
    let composedNode = exposed.composedNode
    let row = exposed.row
    let edited = exposed.edited

    let free = MegaNameLookup.query(AccountUploads.numbered(decomposed, 2))
    #expect(
      edited.name.utf8.elementsEqual(free.utf8),
      "the save did not rename its file to a free name; it is \(edited.name)")
    #expect(edited.identifier == row.identifier)
    #expect(edited.handle != row.handle, "the save made no Version")
    let twin = try await client.node(composedNode.handle)
    #expect(twin.name.utf8.elementsEqual(composed.utf8), "the composed twin was renamed")
    #expect(
      twin.parent == context.documents.handle, "the save became a Version of the composed twin")
    let earlier = try await client.node(decomposedNode.handle)
    #expect(
      earlier.parent == edited.handle,
      "the earlier Version is under \(String(describing: earlier.parent)), not the new node \(edited.handle)"
    )

    // A second save of the renamed file is an ordinary Version: its name no longer
    // reaches the twin, so nothing renames it again.
    let again = try await harness.engine.upload(
      item: edited.identifier,
      template: nil,
      parent: context.documents.identifier,
      name: edited.name,
      kind: .file,
      stagedPath: try stageUpload(
        Data("the second edit".utf8), for: edited.identifier, in: harness),
      options: AccountEngine.UploadOptions(renames: false)
    )
    #expect(again.name == edited.name, "a second save renamed the file again")
    #expect(again.handle != edited.handle)
    let twinAgain = try await client.node(composedNode.handle)
    #expect(twinAgain.parent == context.documents.handle)
  }

  @Test("CONF-15: a staged save that needs the free-name rename still versions its own file")
  func aStagedSaveRenamesAnExposedMember() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let decomposed = "cafe\u{0301}-staged-\(suffix).txt"
    let composed = "café-staged-\(suffix).txt"
    let pair = try await uploadExposedPair(
      client, context, decomposed: decomposed, composed: composed)

    let edited = try await harness.engine.upload(
      item: pair.row.identifier,
      template: nil,
      parent: context.documents.identifier,
      name: decomposed,
      kind: .file,
      stagedPath: try stageUpload(
        Data("the staged edit".utf8), for: pair.row.identifier, in: harness),
      baseVersion: SocketItemVersion(
        content: Data(pair.row.handle.hex.utf8), metadata: Data("m".utf8)),
      options: AccountEngine.UploadOptions(renames: false)
    )

    let free = MegaNameLookup.query(AccountUploads.numbered(decomposed, 2))
    #expect(edited.name.utf8.elementsEqual(free.utf8), "the copy's file was not renamed free")
    #expect(edited.identifier == pair.row.identifier)
    #expect(edited.handle != pair.row.handle)
    let twin = try await client.node(pair.composedNode.handle)
    #expect(twin.name.utf8.elementsEqual(composed.utf8), "the composed twin was renamed")
    #expect(twin.parent == context.documents.handle, "the copy became a Version of the twin")
    let earlier = try await client.node(pair.decomposedNode.handle)
    #expect(earlier.parent == edited.handle, "the copy did not replace its own file's Version")
  }

  @Test("CONF-15: with versioning off the twin survives a save of the exposed member")
  func aSaveWithVersioningOffKeepsTheTwin() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    try await client.setFileVersioning(false)
    let suffix = UUID().uuidString.prefix(6)
    let decomposed = "cafe\u{0301}-\(suffix).txt"
    let composed = "café-\(suffix).txt"
    let exposed = try await saveExposedMember(
      harness, client, context, decomposed: decomposed, composed: composed)
    let composedNode = exposed.composedNode
    let row = exposed.row
    let edited = exposed.edited

    // Without the rename the save replaces the twin when versioning is off, so the
    // twin is gone. The read is optional so the failure names the twin.
    let twin = try? await client.node(composedNode.handle)
    #expect(twin != nil, "the save with versioning off deleted the composed twin")
    #expect(twin?.parent == context.documents.handle, "the twin was replaced or moved")
    #expect(twin?.name.utf8.elementsEqual(composed.utf8) == true)
    #expect(
      edited.name.utf8.elementsEqual(
        MegaNameLookup.query(AccountUploads.numbered(decomposed, 2)).utf8))
  }

  @Test("CONF-15: a rename-save onto a taken name is refused and leaves the exposed file alone")
  func aRefusedRenameSaveLeavesTheExposedFileAlone() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let decomposed = "cafe\u{0301}-\(suffix).txt"
    let composed = "café-\(suffix).txt"
    let pair = try await uploadExposedPair(
      client, context, decomposed: decomposed, composed: composed)
    let taken = "taken-\(suffix).txt"
    _ = try await upload(
      client, name: taken, contents: Data("taken".utf8), in: context.documents)

    // The save asks to rename the file onto the taken name. The collision is
    // checked before MEGA's file is renamed, so the refusal leaves it as it was.
    var refused: (any Error)?
    do {
      _ = try await harness.engine.upload(
        item: pair.row.identifier,
        template: nil,
        parent: context.documents.identifier,
        name: taken,
        kind: .file,
        stagedPath: try stageUpload(
          Data("the rename save".utf8), for: pair.row.identifier, in: harness),
        options: AccountEngine.UploadOptions(renames: true)
      )
    } catch {
      refused = error
    }
    #expect(refused != nil, "the rename-save onto a taken name was not refused")
    let earlier = try await client.node(pair.decomposedNode.handle)
    #expect(
      earlier.name.utf8.elementsEqual(decomposed.utf8),
      "the refused save renamed MEGA's file to \(earlier.name)")
    let row = try await rowWaiting(context.reader, handle: pair.decomposedNode.handle)
    #expect(row.name.utf8.elementsEqual(decomposed.utf8), "the store renamed the refused file")
  }

  @Test("CONF-15: a case twin is not exposed, so a save keeps its name and its own Version")
  func aCaseTwinIsNotExposed() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let upper = try await upload(
      client, name: "Case-\(suffix).txt", contents: Data("upper".utf8), in: context.documents)
    let lower = try await upload(
      client, name: "case-\(suffix).txt", contents: Data("lower".utf8), in: context.documents)
    let row = try await rowWaiting(context.reader, handle: lower.handle)
    _ = try await rowWaiting(context.reader, handle: upper.handle)

    let edited = try await harness.engine.upload(
      item: row.identifier,
      template: nil,
      parent: context.documents.identifier,
      name: "case-\(suffix).txt",
      kind: .file,
      stagedPath: try stageUpload(Data("the edit".utf8), for: row.identifier, in: harness),
      options: AccountEngine.UploadOptions(renames: false)
    )

    #expect(edited.name == "case-\(suffix).txt", "a case twin renamed the save's file")
    let lowerNow = try await client.node(lower.handle)
    #expect(lowerNow.parent == edited.handle, "the save did not become a Version of its own file")
    let upperNow = try await client.node(upper.handle)
    #expect(upperNow.parent == context.documents.handle, "the upper-case file gained a Version")
  }

  @Test("CONF-11: a rename to the other spelling of the same name reaches MEGA")
  func aRenameToAnotherSpellingReachesMega() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let composed = "café-\(suffix).txt"
    let decomposed = "cafe\u{0301}-\(suffix).txt"
    let node = try await upload(
      client, name: composed, contents: Data("composed".utf8), in: context.documents)
    let row = try await rowWaiting(context.reader, handle: node.handle)

    // Swift's `==` calls the two spellings equal, so the change must compare bytes
    // to see a rename at all (CONF-11).
    _ = try await harness.engine.changeItem(
      item: row.identifier, name: decomposed, destination: .parent(context.documents.identifier))

    let renamed = try await client.node(node.handle)
    #expect(
      renamed.name.utf8.elementsEqual(decomposed.utf8),
      "the rename to the other spelling never reached MEGA; MEGA holds \(renamed.name)")
    #expect(renamed.handle == node.handle)
  }

  /// A row for the handle, waited for while the change feed delivers it.
  private func rowWaiting(
    _ reader: ItemStoreReader,
    handle: MegaHandle
  ) async throws -> StoredItem {
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
      if let row = try reader.item(handle: handle) {
        return row
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    throw UploadFailure.itemMissing
  }

  /// The decomposed file and its composed twin, with the decomposed file's row.
  private struct UploadedPair {
    let decomposedNode: MegaNode
    let composedNode: MegaNode
    let row: StoredItem
  }

  /// The nodes and rows the CONF-15 fixture leaves behind.
  private struct ExposedFixture {
    let decomposedNode: MegaNode
    let composedNode: MegaNode
    let row: StoredItem
    let edited: StoredItem
  }

  /// The fixture both CONF-15 saves start from: a decomposed file, and a composed
  /// twin made by renaming a temporary file, so MEGA holds both spellings. Then
  /// one save of the decomposed member, which the rule renames first.
  private func saveExposedMember(
    _ harness: Harness,
    _ client: FakeMega,
    _ context: UploadTestContext,
    decomposed: String,
    composed: String
  ) async throws -> ExposedFixture {
    let pair = try await uploadExposedPair(
      client, context, decomposed: decomposed, composed: composed)
    let row = pair.row
    let edited = try await harness.engine.upload(
      item: row.identifier,
      template: nil,
      parent: context.documents.identifier,
      name: decomposed,
      kind: .file,
      stagedPath: try stageUpload(Data("the edit".utf8), for: row.identifier, in: harness),
      options: AccountEngine.UploadOptions(renames: false)
    )
    return ExposedFixture(
      decomposedNode: pair.decomposedNode, composedNode: pair.composedNode, row: pair.row,
      edited: edited)
  }

  /// The two spellings MEGA ends up holding: a decomposed file, and a composed twin
  /// made by renaming a temporary file. Both rows are waited for.
  private func uploadExposedPair(
    _ client: FakeMega,
    _ context: UploadTestContext,
    decomposed: String,
    composed: String
  ) async throws -> UploadedPair {
    let decomposedNode = try await upload(
      client, name: decomposed, contents: Data("first".utf8), in: context.documents)
    let temporary = try await upload(
      client, name: "temporary-\(UUID().uuidString.prefix(6)).txt",
      contents: Data("second".utf8), in: context.documents)
    let composedNode = try await client.rename(temporary.handle, to: composed)
    let row = try await rowWaiting(context.reader, handle: decomposedNode.handle)
    _ = try await rowWaiting(context.reader, handle: composedNode.handle)
    return UploadedPair(decomposedNode: decomposedNode, composedNode: composedNode, row: row)
  }

  private func secondClient(_ harness: Harness) async throws -> FakeMega {
    let client = FakeMega(server: harness.server)
    _ = try await client.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await client.fetchNodes { _ in
      // The tests need the tree, not fetch progress.
    }
    return client
  }

  private func upload(
    _ client: FakeMega,
    name: String,
    contents: Data,
    in folder: StoredItem
  ) async throws -> MegaNode {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-exposure-\(UUID().uuidString)")
    try contents.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await client.uploadFile(at: url, named: name, in: folder.handle)
  }
}

extension NameExposureTests {
  @Test("CONF-15: a conflicted save beside a twin leaves the cloud version's name and handle")
  func aConflictedSaveKeepsTheCloudVersionName() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let client = try await secondClient(harness)
    defer { Task { try? await client.logout() } }
    let suffix = UUID().uuidString.prefix(6)
    let decomposed = "cafe\u{0301}-conflict-\(suffix).txt"
    let composed = "café-conflict-\(suffix).txt"
    // The Version lands while only the decomposed file holds the name, so the
    // lookup can only replace it. The twin arrives afterwards.
    let first = try await upload(
      client, name: decomposed, contents: Data("first".utf8), in: context.documents)
    let cloud = try await upload(
      client, name: decomposed, contents: Data("MEGA's version".utf8),
      in: context.documents)
    let temporary = try await upload(
      client, name: "temporary-\(UUID().uuidString.prefix(6)).txt",
      contents: Data("twin".utf8), in: context.documents)
    let twin = try await client.rename(temporary.handle, to: composed)
    let row = try #require(
      await rowWaiting(context.reader, handle: cloud.handle),
      "the store never applied MEGA's Version")
    _ = try await rowWaiting(context.reader, handle: twin.handle)

    let edited = try await harness.engine.upload(
      item: row.identifier,
      template: nil,
      parent: context.documents.identifier,
      name: decomposed,
      kind: .file,
      stagedPath: try stageUpload(
        Data("the Mac's edit".utf8), for: row.identifier, in: harness),
      baseVersion: SocketItemVersion(
        content: Data(first.handle.hex.utf8), metadata: Data("m".utf8)),
      options: AccountEngine.UploadOptions(renames: false)
    )

    #expect(edited.conflictedCopy, "the stale base was not a conflict")
    #expect(edited.name.contains(ConflictedCopyName.marker))
    let cloudNode = try await client.node(cloud.handle)
    #expect(
      cloudNode.name.utf8.elementsEqual(decomposed.utf8),
      "the cloud version was renamed to \(cloudNode.name)")
    #expect(cloudNode.parent == context.documents.handle, "the cloud version moved")
    let twinNode = try await client.node(twin.handle)
    #expect(twinNode.name.utf8.elementsEqual(composed.utf8), "the twin was renamed")
    #expect(twinNode.parent == context.documents.handle)
  }
}
