import Foundation
import KumoLogic
import KumoMegaFake

/// A test wrapper that forwards the node feed and the two connection calls to
/// the client it wraps.
protocol ForwardingMega: MegaProtocol {
  var inner: any MegaProtocol { get }
}

extension ForwardingMega {
  func signIn(email: String, password: String, code: String?) async throws -> MegaSession {
    try await inner.signIn(email: email, password: password, code: code)
  }

  func rubbishNode() async throws -> MegaNode {
    try await inner.rubbishNode()
  }

  func observeNodeEvents(
    _ handler: @escaping @Sendable (MegaNodeEvent) -> Void
  ) {
    inner.observeNodeEvents(handler)
  }

  func catchup() async throws {
    try await inner.catchup()
  }

  func reload() async throws {
    try await inner.reload()
  }

  func image(_ kind: MegaImageKind, of handle: MegaHandle, to url: URL) async throws {
    try await inner.image(kind, of: handle, to: url)
  }

  func cancelImage(_ kind: MegaImageKind, of handle: MegaHandle) async {
    await inner.cancelImage(kind, of: handle)
  }

  func fingerprint(of url: URL) async throws -> String {
    try await inner.fingerprint(of: url)
  }

  func versions(of handle: MegaHandle) async throws -> [MegaNode] {
    try await inner.versions(of: handle)
  }

  func copy(_ handle: MegaHandle, to parent: MegaHandle, as name: String) async throws
    -> MegaNode
  {
    try await inner.copy(handle, to: parent, as: name)
  }

  func startStreaming(
    _ handle: MegaHandle,
    from offset: Int64,
    length: Int64,
    as token: MegaStreamToken,
    data: @escaping @Sendable (MegaStreamChunk) -> Bool
  ) async throws {
    try await inner.startStreaming(
      handle, from: offset, length: length, as: token, data: data)
  }

  func cancelStreaming(_ handle: MegaHandle, as token: MegaStreamToken) async {
    await inner.cancelStreaming(handle, as: token)
  }
}

/// Waits for a row at a slash-separated path below the Cloud Drive root.
func waitForRow(
  _ reader: ItemStoreReader,
  _ path: [String],
  timeout: TimeInterval = 10
) async -> StoredItem? {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let row = try? reader.item(at: path) {
      return row
    }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return nil
}

/// A second client of the same fake server, signed in and fetched, so its
/// writes arrive as another device's change. It uploads one file and logs out.
func uploadAsSecondWriter(
  _ harness: Harness,
  name: String,
  temporaryPrefix: String = "kumo-change"
) async throws -> MegaNode {
  let client = FakeMega(server: harness.server)
  _ = try await client.signIn(
    email: harness.fixture.account.email,
    password: MegaFixtures.fakePassword
  )
  try await client.fetchNodes { _ in
    // The test does not need fetch progress.
  }
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("\(temporaryPrefix)-\(UUID().uuidString)")
  try Data("change".utf8).write(to: url)
  defer { try? FileManager.default.removeItem(at: url) }
  let node = try await client.uploadFile(
    at: url,
    named: name,
    in: harness.fixture.folderHandle
  )
  try? await client.logout()
  return node
}
