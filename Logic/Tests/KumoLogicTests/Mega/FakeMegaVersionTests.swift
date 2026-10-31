import Foundation
import KumoLogic
import Testing

@testable import KumoMegaFake

/// The fake's account-wide versioning switch and the two change shapes MEGA
/// uses for a new Version (`docs/research/mega-node-handles.md`).
@Suite("Fake MEGA versions")
struct FakeMegaVersionTests {
  @Test func versioningIsOnByDefaultAndAccountWide() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, server) = try await signedIn(fixture)
    #expect(try await mega.fileVersioning(), "versioning is off by default")

    let second = FakeMega(server: server)
    _ = try await second.signIn(
      email: fixture.account.email, password: MegaFixtures.fakePassword)
    try await second.setFileVersioning(false)
    #expect(try await mega.fileVersioning() == false, "the switch is not account-wide")
    try await second.setFileVersioning(true)
    #expect(try await mega.fileVersioning())
  }

  @Test func aSameNameUploadMakesANewVersionWithANewHandle() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, _) = try await signedIn(fixture)
    let recorder = FakeChangeRecorder()
    mega.observeNodeChanges { recorder.record($0) }
    let first = try await upload("version.txt", "first", in: fixture.folderHandle, with: mega)
    recorder.reset()

    let second = try await upload("version.txt", "second", in: fixture.folderHandle, with: mega)

    #expect(second.handle != first.handle, "a new Version kept its handle")
    let children = try await mega.children(of: fixture.folderHandle)
    #expect(children.contains { $0.handle == second.handle })
    #expect(!children.contains { $0.handle == first.handle }, "the old Version is still a child")
    #expect(try await mega.node(first.handle).parent == second.handle)
    let changes = recorder.batches.flatMap(\.changes)
    #expect(
      changes.contains {
        $0.node.handle == first.handle && !$0.isRemoved && $0.node.parent == second.handle
      },
      "the old node's change does not name the new file as its parent")
    #expect(changes.contains { $0.node.handle == second.handle && !$0.isRemoved })
  }

  @Test func versioningOffReplacesTheOldFileInOneBatch() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, _) = try await signedIn(fixture)
    try await mega.setFileVersioning(false)
    let recorder = FakeChangeRecorder()
    mega.observeNodeChanges { recorder.record($0) }
    let first = try await upload("replaced.txt", "first", in: fixture.folderHandle, with: mega)
    recorder.reset()

    let second = try await upload("replaced.txt", "second", in: fixture.folderHandle, with: mega)

    #expect(second.handle != first.handle)
    #expect(recorder.count == 1, "versioning off split the replacement across callbacks")
    #expect(recorder.batches[0].changes.contains { $0.node.handle == first.handle && $0.isRemoved })
    #expect(
      recorder.batches[0].changes.contains { $0.node.handle == second.handle && !$0.isRemoved })
    await #expect(throws: MegaError.nodeNotFound(first.handle)) {
      _ = try await mega.node(first.handle)
    }
  }

  @Test(
    "a split Version delivers the old and new halves as two callbacks",
    arguments: [false, true]
  )
  func splitVersionDeliversTwoCallbacks(newFirst: Bool) async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, server) = try await signedIn(fixture)
    let first = try await upload("split.txt", "first", in: fixture.folderHandle, with: mega)
    server.setSplitVersionChanges(true, newFirst: newFirst, for: fixture.account.email)
    let recorder = FakeChangeRecorder()
    mega.observeNodeChanges { recorder.record($0) }

    let second = try await upload("split.txt", "second", in: fixture.folderHandle, with: mega)

    #expect(recorder.count == 2, "the halves did not arrive as two callbacks")
    let halves = recorder.batches.map(\.changes)
    let oldFirst = halves[0].contains { $0.node.handle == first.handle }
    #expect(oldFirst == !newFirst, "the halves arrived in the wrong order")
    #expect(halves[0].count == 1)
    #expect(halves[1].count == 1)
    let newIndex = oldFirst ? 1 : 0
    #expect(halves[newIndex].contains { $0.node.handle == second.handle })
  }

  private func upload(
    _ name: String,
    _ contents: String,
    in parent: MegaHandle,
    with mega: FakeMega
  ) async throws -> MegaNode {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-fake-\(UUID().uuidString).txt")
    try Data(contents.utf8).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    return try await mega.uploadFile(at: url, named: name, in: parent)
  }

  private func signedIn(_ fixture: MegaFixture) async throws -> (FakeMega, FakeMegaServer) {
    let server = FakeMegaServer(
      accounts: [FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)]
    )
    let mega = FakeMega(server: server)
    _ = try await mega.signIn(
      email: fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await mega.fetchNodes { _ in }
    return (mega, server)
  }
}
