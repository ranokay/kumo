import Foundation
import KumoLogic
import KumoMegaFake
import Testing

// Thumbnail tests' setup, shared by the suites that read the app's answer.

/// The router's progress sink for thumbnail tests, which check the answer only.
let ignoreProgress: @Sendable (SocketProgress) -> Void = { _ in
  // Thumbnail tests assert on the answer, not on progress frames.
}

func signInFirstAccount(_ harness: Harness) async throws -> AccountRecord {
  try await harness.engine.signIn(
    email: harness.fixture.account.email,
    password: MegaFixtures.fakePassword
  )
}

/// A second engine over the harness's store, registry and sessions, as another
/// process would build one. It has not signed in or resumed, so its thumbnail
/// gate is still closed.
func makeUnreadyEngine(
  _ harness: Harness,
  domainIdentifier: String,
  megaFactory: (any MegaFactory)? = nil
) -> AccountEngine {
  AccountEngine(
    domainIdentifier: domainIdentifier,
    paths: .init(
      store: harness.storeDirectory,
      downloads: harness.downloadsBase,
      uploads: harness.uploadsBase
    ),
    ports: .init(
      megaFactory: megaFactory ?? harness.factory,
      registry: harness.registry,
      sessions: harness.sessions,
      fileProvider: harness.manager
    ),
    clock: harness.clock
  )
}

/// Sends one thumbnail call through the router and returns its images by item.
func fetchThumbnails(
  _ harness: Harness,
  _ record: AccountRecord,
  items: [StoredItem],
  router: ExtensionRequestRouter? = nil
) async throws -> [ItemIdentifier: SocketThumbnail] {
  let router =
    router ?? ExtensionRequestRouter(engine: harness.engine, appDescription: "Kumo")
  let call = UUID()
  let answer = await router.handle(
    .fetchThumbnails(
      id: call,
      domain: record.domainIdentifier,
      items: items.map(\.identifier.hex)
    ),
    send: ignoreProgress
  )
  guard case .thumbnails(let answerID, let images) = answer else {
    Issue.record("the call did not answer with thumbnails: \(answer)")
    return [:]
  }
  #expect(answerID == call)
  var byItem: [ItemIdentifier: SocketThumbnail] = [:]
  for image in images {
    guard let item = ItemIdentifier(hex: image.item) else {
      Issue.record("the answer named an invalid item \(image.item)")
      continue
    }
    byItem[item] = image
  }
  return byItem
}
