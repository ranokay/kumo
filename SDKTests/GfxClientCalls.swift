import KumoMega

/// The `KumoMegaClient` calls GFX-9 makes, as async wrappers. The SDK suite
/// normally goes through `MegaSDKAdapter`, whose calls keep it alive until they
/// finish; this test needs to drop the client mid-render.
func signIn(_ client: KumoMegaClient, _ credentials: MegaCredentials) async throws -> String {
  try await withCheckedThrowingContinuation { continuation in
    client.signIn(
      withEmail: credentials.email, password: credentials.password, code: nil
    ) { session, _, failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
        return
      }
      guard let session else {
        continuation.resume(throwing: GfxTestError.failed("sign-in returned no session"))
        return
      }
      continuation.resume(returning: session)
    }
  }
}

func fetchNodes(_ client: KumoMegaClient) async throws {
  try await withCheckedThrowingContinuation {
    (continuation: CheckedContinuation<Void, any Error>) in
    client.fetchNodes(
      progress: { _ in },
      completion: { failure in
        if let failure {
          continuation.resume(throwing: GfxTestError.failed(failure.message))
        } else {
          continuation.resume()
        }
      }
    )
  }
}

/// A node's handle and name, in a value Swift's concurrency checking can send.
struct NodeRef: Sendable {
  let handle: UInt64
  let name: String
  let isFolder: Bool

  init(_ node: KumoMegaNode) {
    handle = node.handle
    name = node.name
    isFolder = node.kind == .folder
  }
}

func rootNode(_ client: KumoMegaClient) async throws -> NodeRef {
  try await withCheckedThrowingContinuation { continuation in
    client.rootNode { node, failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
        return
      }
      guard let node else {
        continuation.resume(throwing: GfxTestError.failed("the root is missing"))
        return
      }
      continuation.resume(returning: NodeRef(node))
    }
  }
}

func findOrCreateFolder(
  named name: String, in parent: UInt64, client: KumoMegaClient
) async throws -> NodeRef {
  let children: [NodeRef] = try await withCheckedThrowingContinuation { continuation in
    client.childrenOfFolder(withHandle: parent) { children, failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
        return
      }
      continuation.resume(returning: (children ?? []).map(NodeRef.init))
    }
  }
  if let existing = children.first(where: { $0.name == name && $0.isFolder }) {
    return existing
  }
  return try await createFolder(named: name, in: parent, client: client)
}

func createFolder(named name: String, in parent: UInt64, client: KumoMegaClient) async throws
  -> NodeRef
{
  try await withCheckedThrowingContinuation { continuation in
    client.createFolder(withName: name, parent: parent) { folder, failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
        return
      }
      guard let folder else {
        continuation.resume(throwing: GfxTestError.failed("createFolder returned no folder"))
        return
      }
      continuation.resume(returning: NodeRef(folder))
    }
  }
}

func resume(_ client: KumoMegaClient, session: String) async throws {
  try await withCheckedThrowingContinuation {
    (continuation: CheckedContinuation<Void, any Error>) in
    client.resume(withSession: session) { _, failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
      } else {
        continuation.resume()
      }
    }
  }
}

func removeNode(_ client: KumoMegaClient, handle: UInt64) async throws {
  try await withCheckedThrowingContinuation {
    (continuation: CheckedContinuation<Void, any Error>) in
    client.removeNode(withHandle: handle) { failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
      } else {
        continuation.resume()
      }
    }
  }
}

func logout(_ client: KumoMegaClient) async throws {
  try await withCheckedThrowingContinuation {
    (continuation: CheckedContinuation<Void, any Error>) in
    client.logout { failure in
      if let failure {
        continuation.resume(throwing: GfxTestError.failed(failure.message))
      } else {
        continuation.resume()
      }
    }
  }
}
