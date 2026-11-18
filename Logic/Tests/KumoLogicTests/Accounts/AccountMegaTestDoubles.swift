import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization

final class RecordingSessionStore: SessionStore, @unchecked Sendable {
  private struct State {
    var tokens: [MegaHandle: String] = [:]
  }

  private let state = Mutex(State())

  func save(token: String, for userHandle: MegaHandle) throws {
    state.withLock { state in
      state.tokens[userHandle] = token
    }
  }

  func token(for userHandle: MegaHandle) throws -> String? {
    state.withLock { $0.tokens[userHandle] }
  }

  func delete(for userHandle: MegaHandle) throws {
    _ = state.withLock { state in
      state.tokens.removeValue(forKey: userHandle)
    }
  }
}

final class RecordingMegaFactory: MegaFactory, @unchecked Sendable {
  private struct State {
    var made: [String] = []
    var discarded: [String] = []
  }

  private let server: FakeMegaServer
  private let fetchError: MegaError?
  private let state = Mutex(State())

  init(server: FakeMegaServer, fetchError: MegaError? = nil) {
    self.server = server
    self.fetchError = fetchError
  }

  var madeDomainIdentifiers: [String] {
    state.withLock { $0.made }
  }

  var discardedDomainIdentifiers: [String] {
    state.withLock { $0.discarded }
  }

  func makeMega(for domainIdentifier: String) -> any MegaProtocol {
    state.withLock { $0.made.append(domainIdentifier) }
    return FakeMega(server: server, fetchError: fetchError)
  }

  func discardMega(for domainIdentifier: String) {
    state.withLock { $0.discarded.append(domainIdentifier) }
  }
}
