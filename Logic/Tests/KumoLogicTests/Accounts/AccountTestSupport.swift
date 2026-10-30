// The ports are async; these test doubles answer without suspension.
// swiftlint:disable async_without_await

import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization

/// Records the File Provider calls the engine makes and reads the store at the
/// moment a domain is added, so a test can show the store was already full.
final class RecordingFileProviderManager: FileProviderManaging, @unchecked Sendable {
  struct Add: Sendable, Equatable {
    let identifier: String
    let displayName: String
    let itemCountAtAdd: Int?
  }

  private struct State {
    var adds: [Add] = []
    var domains: [String] = []
    var states: [FileProviderDomainState] = []
    var stabilizationCalls: [String] = []
  }

  private let storeDirectory: URL
  private let stabilizationError: (any Error)?
  private let state = Mutex(State())

  init(storeDirectory: URL, stabilizationError: (any Error)? = nil) {
    self.storeDirectory = storeDirectory
    self.stabilizationError = stabilizationError
  }

  var adds: [Add] {
    state.withLock { $0.adds }
  }

  var domains: [String] {
    state.withLock { $0.domains }
  }

  func addDomain(identifier: String, displayName: String) async throws {
    let reader = ItemStoreReader(url: storeDirectory.appendingPathComponent("\(identifier).sqlite"))
    let count = try? reader.itemCount()
    state.withLock { state in
      state.adds.append(
        Add(identifier: identifier, displayName: displayName, itemCountAtAdd: count))
      state.domains.append(identifier)
    }
  }

  func domainIdentifiers() async throws -> [String] {
    domains
  }

  var stabilizationCalls: [String] {
    state.withLock { $0.stabilizationCalls }
  }

  func setStates(_ states: [FileProviderDomainState]) {
    state.withLock { $0.states = states }
  }

  func domainStates() async throws -> [FileProviderDomainState] {
    state.withLock { state in
      if state.states.isEmpty {
        return state.domains.map {
          FileProviderDomainState(
            identifier: $0,
            displayName: $0,
            userEnabled: true,
            finderPath: nil
          )
        }
      }
      return state.states
    }
  }

  func waitForStabilization(identifier: String, timeout _: TimeInterval) async throws {
    state.withLock { $0.stabilizationCalls.append(identifier) }
    if let stabilizationError { throw stabilizationError }
  }

  func removeDomain(identifier: String) {
    state.withLock { state in
      state.domains.removeAll { $0 == identifier }
      state.states.removeAll { $0.identifier == identifier }
    }
  }
}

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

func makeTemporaryDirectory(_ name: String) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-\(name)-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

// swiftlint:enable async_without_await
