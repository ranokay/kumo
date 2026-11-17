import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization

final class StorageFailingMega: ForwardingMega, @unchecked Sendable {
  let inner: any MegaProtocol
  private let changes: AsyncStream<MegaStorageState>
  private let continuation: AsyncStream<MegaStorageState>.Continuation
  private let storageReadsFail = Mutex(true)

  init(inner: any MegaProtocol) {
    self.inner = inner
    let (stream, continuation) = AsyncStream.makeStream(
      of: MegaStorageState.self,
      bufferingPolicy: .unbounded
    )
    changes = stream
    self.continuation = continuation
  }

  func emit(_ state: MegaStorageState) {
    continuation.yield(state)
  }

  func setStorageReadsFail(_ fail: Bool) {
    storageReadsFail.withLock { $0 = fail }
  }

  func accountDetails() async throws -> MegaAccountDetails {
    if storageReadsFail.withLock({ $0 }) {
      throw MegaError.mega(code: -2, message: "account details unavailable")
    }
    return try await inner.accountDetails()
  }

  func storageState() async throws -> MegaStorageState {
    if storageReadsFail.withLock({ $0 }) {
      throw MegaError.mega(code: -2, message: "storage state unavailable")
    }
    return try await inner.storageState()
  }

  func storageStateChanges() -> AsyncStream<MegaStorageState> {
    changes
  }

  func signIn(email: String, password: String, code: String?) async throws -> MegaSession {
    try await inner.signIn(email: email, password: password, code: code)
  }

  func resume(_ session: MegaSession) async throws -> MegaHandle {
    try await inner.resume(session)
  }

  func fetchNodes(progress: @escaping @Sendable (MegaFetchProgress) -> Void) async throws {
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

final class StorageFailingFactory: MegaFactory, @unchecked Sendable {
  let mega: StorageFailingMega

  init(server: FakeMegaServer) {
    mega = StorageFailingMega(inner: FakeMega(server: server))
  }

  func makeMega(for _: String) -> any MegaProtocol {
    mega
  }

  func discardMega(for _: String) {
    // The test's client is not cached anywhere.
  }
}
