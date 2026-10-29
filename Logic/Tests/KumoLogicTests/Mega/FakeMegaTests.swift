import KumoLogic
import KumoMegaFake
import Testing

/// Checks the fake's own invariants: the contract suite above proves the shared
/// behaviour, and these prove the handle rules and the Rubbish Bin.
@Suite("Fake MEGA")
struct FakeMegaTests {
  @Test func createFolderMintsUniqueHandlesDistinctFromTheUserHandle() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, _) = try await signedIn(fixture)
    let root = try await mega.rootNode()

    var minted: Set<MegaHandle> = []
    for index in 0..<32 {
      let folder = try await mega.createFolder(named: "minted-\(index)", in: root.handle)
      #expect(folder.handle != fixture.account.userHandle, "a node got the user handle")
      #expect(
        !fixture.nodes.contains { $0.handle == folder.handle }, "a node reused a fixture handle")
      #expect(minted.insert(folder.handle).inserted, "handle \(folder.handle) was reused")
    }
  }

  @Test func removingIsPermanentAndKeepsHandlesOutOfUse() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, server) = try await signedIn(fixture)
    let root = try await mega.rootNode()

    let parent = try await mega.createFolder(named: "doomed", in: root.handle)
    let child = try await mega.createFolder(named: "child", in: parent.handle)
    try await mega.remove(parent.handle)

    #expect(
      server.rubbishBinHandles(for: fixture.account.email).isEmpty,
      "remove put the node in the Rubbish Bin")
    await #expect(throws: MegaError.nodeNotFound(parent.handle)) {
      _ = try await mega.node(parent.handle)
    }
    await #expect(throws: MegaError.nodeNotFound(child.handle)) {
      _ = try await mega.node(child.handle)
    }

    let replacement = try await mega.createFolder(named: "doomed", in: root.handle)
    #expect(replacement.handle != parent.handle)
    #expect(replacement.handle != child.handle)
  }

  @Test func duplicateFolderNamesAreRefused() async throws {
    let fixture = MegaFixtures.secondAccount
    let (mega, _) = try await signedIn(fixture)
    let root = try await mega.rootNode()

    _ = try await mega.createFolder(named: "duplicate", in: root.handle)
    await #expect(throws: MegaError.alreadyExists("duplicate")) {
      _ = try await mega.createFolder(named: "duplicate", in: root.handle)
    }
  }

  @Test func handlesStayStableAcrossFetches() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, _) = try await signedIn(fixture)

    let root = try await mega.rootNode()
    let file = try await mega.node(fixture.fileHandle)
    try await mega.fetchNodes { _ in }
    let rootAgain = try await mega.rootNode()
    let fileAgain = try await mega.node(fixture.fileHandle)

    #expect(root == rootAgain)
    #expect(file == fileAgain)
  }

  @Test func aSessionCreatedOnOneClientResumesOnAnother() async throws {
    let fixture = MegaFixtures.secondAccount
    let server = makeServer(fixture)
    let first = FakeMega(server: server)
    let session = try await first.signIn(
      email: fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let second = FakeMega(server: server)
    let userHandle = try await second.resume(session)
    #expect(userHandle == fixture.account.userHandle)
    try await second.fetchNodes { _ in }
    #expect(try await second.account() == fixture.account)
    _ = try await second.rootNode()
    try await second.logout()

    let third = FakeMega(server: server)
    await #expect(throws: MegaError.sessionExpired) {
      _ = try await third.resume(session)
    }
    try? await first.logout()
  }

  private func signedIn(_ fixture: MegaFixture) async throws -> (FakeMega, FakeMegaServer) {
    let server = makeServer(fixture)
    let mega = FakeMega(server: server)
    _ = try await mega.signIn(
      email: fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await mega.fetchNodes { _ in }
    return (mega, server)
  }

  private func makeServer(_ fixture: MegaFixture) -> FakeMegaServer {
    FakeMegaServer(
      accounts: [FakeMegaAccount(fixture: fixture, password: MegaFixtures.fakePassword)]
    )
  }
}
