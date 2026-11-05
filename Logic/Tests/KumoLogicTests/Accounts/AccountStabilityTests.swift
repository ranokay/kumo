import Foundation
import KumoLogic
import KumoMegaFake
import Testing

@Suite("Account stability")
struct AccountStabilityTests {
  @Test func waitingUntilStableCallsFileProviderThenReturns() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: "/Users/test/Library/CloudStorage/Kumo-kumo@example.com"
      )
    ])

    _ = try await harness.engine.waitUntilStable(timeout: 5)

    #expect(harness.manager.stabilizationCalls == [harness.engine.domainIdentifier])
  }

  @Test func anotherDriveBeingOffDoesNotBlockThisAccountsWait() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: nil
      ),
      FileProviderDomainState(
        identifier: "kumo-debug",
        displayName: "Kumo Dev Debug",
        userEnabled: false,
        finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
      ),
    ])

    _ = try await harness.engine.waitUntilStable(timeout: 5)

    #expect(harness.manager.stabilizationCalls == [harness.engine.domainIdentifier])
  }

  @Test func aTurnedOffDriveFailsBeforeWaiting() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "Kumo Dev Debug",
        userEnabled: false,
        finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
      )
    ])

    do {
      _ = try await harness.engine.waitUntilStable(timeout: 5)
      Issue.record("a turned-off Drive was waited on")
    } catch let error as AccountEngine.StabilityError {
      #expect(
        error
          == .driveTurnedOff(
            displayName: "Kumo Dev Debug",
            finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
          )
      )
    }
    #expect(harness.manager.stabilizationCalls.isEmpty)
  }

  @Test func aFileProviderWaitFailureIsReported() async throws {
    let root = try makeTemporaryDirectory("engine-stability-failure")
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = RecordingFileProviderManager(
      storeDirectory: root.appendingPathComponent("ItemStore", isDirectory: true),
      stabilizationError: PendingWorkError.timedOut
    )
    let harness = try makeHarness(
      directory: root,
      options: HarnessOptions(
        manager: manager,
      )
    )
    manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: nil
      )
    ])

    do {
      _ = try await harness.engine.waitUntilStable(timeout: 5)
      Issue.record("a failed waitForStabilization was ignored")
    } catch let error as AccountEngine.StabilityError {
      guard case .systemWaitFailed = error else {
        Issue.record("unexpected stability error \(error)")
        return
      }
    }
  }

  @Test func onlyTheSystemWaitTimeoutIsRecognised() {
    let timeout = String(
      describing: AccountEngine.StabilityError.systemWaitFailed(
        AccountEngine.StabilityError.systemWaitTimeoutMessage(identifier: "domain")
      )
    )
    #expect(AccountEngine.StabilityError.isSystemWaitTimeout(timeout))
    #expect(
      !AccountEngine.StabilityError.isSystemWaitTimeout(
        String(describing: AccountEngine.StabilityError.timedOut)
      )
    )
    #expect(
      !AccountEngine.StabilityError.isSystemWaitTimeout(
        String(
          describing: AccountEngine.StabilityError.systemWaitFailed(
            "Kumo Dev has no Drive with identifier domain"
          )
        )
      )
    )
    #expect(
      !AccountEngine.StabilityError.isSystemWaitTimeout(
        String(
          describing: AccountEngine.StabilityError.driveTurnedOff(
            displayName: "kumo@example.com",
            finderPath: nil
          )
        )
      )
    )
  }

  @Test func readingARowByPathUsesTheAccountStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let row = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    #expect(row.name == "budget.csv")
    #expect(row.size == 76)
  }

  @Test func waitingUntilStableWaitsForSignInToFinish() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let gate = FetchGate()
    let mega = GatedMega(inner: FakeMega(server: harness.server), gate: gate)
    let engine = AccountEngine(
      domainIdentifier: "stability-race",
      paths: .init(
        store: harness.directory.appendingPathComponent("ItemStore", isDirectory: true),
        downloads: harness.downloadsDirectory
      ),
      ports: .init(
        megaFactory: SingleMegaFactory(mega: mega),
        registry: harness.registry,
        sessions: harness.sessions,
        fileProvider: harness.manager
      )
    )
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: nil
      )
    ])

    let signIn = Task {
      try await engine.signIn(
        email: harness.fixture.account.email,
        password: MegaFixtures.fakePassword
      )
    }
    await gate.waitUntilStarted()

    do {
      _ = try await engine.waitUntilStable(timeout: 0.2)
      Issue.record("waitUntilStable ignored Kumo's pending sign-in")
    } catch let error as AccountEngine.StabilityError {
      #expect(error == .timedOut)
    }
    #expect(
      harness.manager.stabilizationCalls.isEmpty,
      "the system wait began while Kumo's own sign-in was still pending")

    await gate.release()
    _ = try await signIn.value
    _ = try await engine.waitUntilStable(timeout: 2)
    #expect(harness.manager.stabilizationCalls.count == 1)
  }
}

/// Holds `fetchNodes` until the test releases it.
actor FetchGate {
  private var started = false
  private var startedWaiter: CheckedContinuation<Void, Never>?
  private var releaseWaiter: CheckedContinuation<Void, Never>?
  private var released = false

  func waitUntilStarted() async {
    if started { return }
    await withCheckedContinuation { startedWaiter = $0 }
  }

  func startedAndWait() async {
    started = true
    startedWaiter?.resume()
    startedWaiter = nil
    if released { return }
    await withCheckedContinuation { releaseWaiter = $0 }
  }

  func release() {
    released = true
    releaseWaiter?.resume()
    releaseWaiter = nil
  }
}

final class GatedMega: ForwardingMega, @unchecked Sendable {
  let inner: any MegaProtocol
  private let gate: FetchGate

  init(inner: FakeMega, gate: FetchGate) {
    self.inner = inner
    self.gate = gate
  }

  func signIn(email: String, password: String) async throws -> MegaSession {
    try await inner.signIn(email: email, password: password)
  }

  func resume(_ session: MegaSession) async throws -> MegaHandle {
    try await inner.resume(session)
  }

  func fetchNodes(progress: @escaping @Sendable (MegaFetchProgress) -> Void) async throws {
    await gate.startedAndWait()
    try await inner.fetchNodes(progress: progress)
  }

  func rootNode() async throws -> MegaNode {
    try await inner.rootNode()
  }

  func children(of folder: MegaHandle) async throws -> [MegaNode] {
    try await inner.children(of: folder)
  }

  func node(_ handle: MegaHandle) async throws -> MegaNode {
    try await inner.node(handle)
  }

  func account() async throws -> MegaAccount {
    try await inner.account()
  }

  func fileVersioning() async throws -> Bool {
    try await inner.fileVersioning()
  }

  func setFileVersioning(_ enabled: Bool) async throws {
    try await inner.setFileVersioning(enabled)
  }

  func accountDetails() async throws -> MegaAccountDetails {
    try await inner.accountDetails()
  }

  func storageState() async throws -> MegaStorageState {
    try await inner.storageState()
  }

  func storageStateChanges() -> AsyncStream<MegaStorageState> {
    inner.storageStateChanges()
  }

  func createFolder(named name: String, in parent: MegaHandle) async throws -> MegaNode {
    try await inner.createFolder(named: name, in: parent)
  }

  func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    as token: MegaUploadToken,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> MegaNode {
    try await inner.uploadFile(
      at: url, named: name, in: parent, as: token, progress: progress)
  }

  func cancelUpload(as token: MegaUploadToken) async {
    await inner.cancelUpload(as: token)
  }

  func rename(_ handle: MegaHandle, to name: String) async throws -> MegaNode {
    try await inner.rename(handle, to: name)
  }

  func move(_ handle: MegaHandle, to parent: MegaHandle) async throws -> MegaNode {
    try await inner.move(handle, to: parent)
  }

  func remove(_ handle: MegaHandle) async throws {
    try await inner.remove(handle)
  }

  func download(
    _ handle: MegaHandle,
    as token: MegaDownloadToken,
    to url: URL,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws {
    try await inner.download(handle, as: token, to: url, progress: progress)
  }

  func cancelDownload(_ handle: MegaHandle, as token: MegaDownloadToken) async {
    await inner.cancelDownload(handle, as: token)
  }

  func downloadCompletions() -> AsyncStream<MegaDownloadCompletion> {
    inner.downloadCompletions()
  }

  func retryPendingConnections() async throws {
    try await inner.retryPendingConnections()
  }

  func logout() async throws {
    try await inner.logout()
  }
}

final class SingleMegaFactory: MegaFactory, @unchecked Sendable {
  private let mega: any MegaProtocol

  init(mega: any MegaProtocol) {
    self.mega = mega
  }

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    mega
  }

  func discardMega(for domainIdentifier: String) {
    // The test's client is not cached anywhere.
  }
}
