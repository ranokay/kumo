import KumoLogic
import Synchronization
import Testing

@testable import KumoMegaFake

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

  @Test func movingToTheRubbishBinKeepsTheHandle() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, server) = try await signedIn(fixture)
    let root = try await mega.rootNode()
    let bin = try await mega.rubbishNode()
    #expect(bin == fixture.rubbishNode)
    let file = try await mega.node(fixture.fileHandle)

    let trashed = try await mega.move(file.handle, to: bin.handle)
    #expect(trashed.handle == file.handle, "trashing changed the handle")
    #expect(trashed.parent == bin.handle)
    #expect(server.rubbishBinHandles(for: fixture.account.email) == [file.handle])

    let restored = try await mega.move(file.handle, to: root.handle)
    #expect(restored.handle == file.handle)
    #expect(restored.parent == root.handle)
    #expect(server.rubbishBinHandles(for: fixture.account.email).isEmpty)
    _ = try await mega.move(file.handle, to: try #require(fixture.fileNode?.parent))
  }

  @Test func storageStatesReachOnlyTheAccountTheyBelongTo() async throws {
    let firstFixture = MegaFixtures.firstAccount
    let secondFixture = MegaFixtures.secondAccount
    let server = FakeMegaServer(
      accounts: [
        FakeMegaAccount(fixture: firstFixture, password: MegaFixtures.fakePassword),
        FakeMegaAccount(fixture: secondFixture, password: MegaFixtures.fakePassword),
      ]
    )
    let first = FakeMega(server: server)
    let second = FakeMega(server: server)
    _ = try await first.signIn(
      email: firstFixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await first.fetchNodes { _ in
      // The fake answers at once; this test only needs the tree in each client.
    }
    _ = try await second.signIn(
      email: secondFixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await second.fetchNodes { _ in
      // The fake answers at once; this test only needs the tree in each client.
    }

    #expect(try await first.storageState() == .green)
    #expect(try await second.storageState() == .green)
    var firstChanges = first.storageStateChanges().makeAsyncIterator()
    for state in [MegaStorageState.orange, .red, .paywall] {
      server.setStorageState(state, for: firstFixture.account.email)
      #expect(await firstChanges.next() == state, "the client did not receive \(state)")
      #expect(try await first.storageState() == state)
      #expect(try await second.storageState() == .green)
    }

    let secondChanges = second.storageStateChanges()
    let received = await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        var iterator = secondChanges.makeAsyncIterator()
        return await iterator.next() != nil
      }
      group.addTask {
        try? await Task.sleep(for: .milliseconds(200))
        return false
      }
      let value = await group.next() ?? false
      group.cancelAll()
      return value
    }
    #expect(!received, "the other Account received a storage change")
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

  @Test func aRevokedSessionCannotWriteOrFetch() async throws {
    let fixture = MegaFixtures.firstAccount
    let server = makeServer(fixture)
    let first = FakeMega(server: server)
    let session = try await first.signIn(
      email: fixture.account.email,
      password: MegaFixtures.fakePassword
    )
    try await first.fetchNodes { _ in }
    let root = try await first.rootNode()

    let second = FakeMega(server: server)
    _ = try await second.resume(session)
    try await second.logout()

    await #expect(throws: MegaError.sessionExpired) {
      _ = try await first.createFolder(named: "after-revoke", in: root.handle)
    }
    await #expect(throws: MegaError.sessionExpired) {
      try await first.remove(root.handle)
    }
    await #expect(throws: MegaError.sessionExpired) {
      try await first.fetchNodes { _ in }
    }
    // The tree is local, so it still answers after the Session ends, as the SDK
    // cache does; only server operations and the next logout fail.
    #expect(try await first.rootNode() == root)
    await #expect(throws: MegaError.sessionExpired) {
      try await first.logout()
    }
  }

  @Test func changesStayInsideTheirAccount() async throws {
    let first = MegaFixtures.firstAccount
    let second = MegaFixtures.secondAccount
    let server = FakeMegaServer(
      accounts: [
        FakeMegaAccount(fixture: first, password: MegaFixtures.fakePassword),
        FakeMegaAccount(fixture: second, password: MegaFixtures.fakePassword),
      ]
    )
    let firstClient = FakeMega(server: server)
    _ = try await firstClient.signIn(
      email: first.account.email, password: MegaFixtures.fakePassword)
    try await firstClient.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let secondClient = FakeMega(server: server)
    _ = try await secondClient.signIn(
      email: second.account.email, password: MegaFixtures.fakePassword)
    try await secondClient.fetchNodes { _ in
      // The test does not need fetch progress.
    }

    let firstChanges = FakeChangeRecorder()
    let secondChanges = FakeChangeRecorder()
    firstClient.observeNodeChanges { firstChanges.record($0) }
    secondClient.observeNodeChanges { secondChanges.record($0) }

    let root = try await firstClient.rootNode()
    _ = try await firstClient.createFolder(named: "only-first", in: root.handle)

    #expect(firstChanges.count == 1)
    #expect(secondChanges.count == 0, "a change crossed into another Account's feed")

    try await firstClient.logout()
    let firstAgain = FakeMega(server: server)
    _ = try await firstAgain.signIn(
      email: first.account.email, password: MegaFixtures.fakePassword)
    try await firstAgain.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let firstRoot = try await firstAgain.rootNode()
    _ = try await firstAgain.createFolder(named: "after-logout", in: firstRoot.handle)
    #expect(firstChanges.count == 1, "a logged-out client kept its feed")

    _ = try await firstClient.signIn(
      email: second.account.email, password: MegaFixtures.fakePassword)
    try await firstClient.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let secondRoot = try await secondClient.rootNode()
    _ = try await secondClient.createFolder(named: "after-rebind", in: secondRoot.handle)
    #expect(firstChanges.count == 2, "the feed did not follow the new Session")
    #expect(secondChanges.count == 1)
  }

  @Test func aRevokedSessionLosesItsChangeListener() async throws {
    let fixture = MegaFixtures.firstAccount
    let server = makeServer(fixture)
    let client = FakeMega(server: server)
    let session = try await client.signIn(
      email: fixture.account.email, password: MegaFixtures.fakePassword)
    try await client.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let recorder = FakeChangeRecorder()
    client.observeNodeChanges { recorder.record($0) }

    let writer = FakeMega(server: server)
    _ = try await writer.signIn(
      email: fixture.account.email, password: MegaFixtures.fakePassword)
    try await writer.fetchNodes { _ in
      // The test does not need fetch progress.
    }
    let root = try await writer.rootNode()
    _ = try await writer.createFolder(named: "before-revoke", in: root.handle)
    #expect(recorder.count == 1)

    _ = server.logout(token: session.token)
    await #expect(throws: MegaError.sessionExpired) {
      try await client.logout()
    }
    _ = try await writer.createFolder(named: "after-revoke", in: root.handle)
    #expect(recorder.count == 1, "a revoked Session kept its feed")
  }

  @Test func movingAFolderIntoItselfOrItsChildIsRefused() async throws {
    let fixture = MegaFixtures.firstAccount
    let (mega, _) = try await signedIn(fixture)
    let root = try await mega.rootNode()
    let parent = try await mega.createFolder(named: "parent", in: root.handle)
    let child = try await mega.createFolder(named: "child", in: parent.handle)

    await #expect(throws: MegaError.nodeNotFound(child.handle)) {
      _ = try await mega.move(parent.handle, to: child.handle)
    }
    await #expect(throws: MegaError.nodeNotFound(parent.handle)) {
      _ = try await mega.move(parent.handle, to: parent.handle)
    }
    #expect(try await mega.children(of: parent.handle).contains { $0.handle == child.handle })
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

final class FakeChangeRecorder: @unchecked Sendable {
  private let state = Mutex<[MegaNodeChangeBatch]>([])

  func record(_ batch: MegaNodeChangeBatch) {
    state.withLock { $0.append(batch) }
  }

  var count: Int {
    state.withLock { $0.count }
  }

  var batches: [MegaNodeChangeBatch] {
    state.withLock { $0 }
  }

  func reset() {
    state.withLock { $0.removeAll() }
  }
}
