import Foundation
import KumoLogic

struct FakeExtensionOptions: Sendable {
  var holds = false
  var answersFailure = false
  var creationIdentifier = ItemIdentifier(rawValue: 0xFFFF_0000_0000_0200)
  var holdsUpload = false
  var answersUploadFailure: SocketUploadFailureCode?
  var answersDeleteFailure: SocketUploadFailureCode?
  /// The row a delete answers as a refused deletion, so the extension has an
  /// item to give the system (ADR-0005, CONF-7).
  var answersDeletionRejectedItem: SocketItem?
  /// The item a create or modify call answers with as the existing name clash.
  var answersCollision: SocketItem?
  /// The row a re-import answers with. nil means the store has no row for the
  /// item, so the call creates it (ADR-0003, CONF-12).
  var reimportItem: SocketItem?
  /// Whether a re-import's row is stale, so the system fetches its contents.
  var reimportFetchesContent = false
}

struct FakeThumbnailOptions: Sendable {
  var answers: [String: SocketThumbnail] = [:]
  var holdsCall = false
}

/// One partial call the fake app received.
struct RecordedPartial: Sendable, Equatable {
  let id: UUID
  let item: String
  let offset: Int64
  let length: Int64
  let alignment: Int64
}

struct RecordedCreation: Sendable, Equatable {
  let id: UUID
  let domain: String
  let template: String
  let parent: String?
  let name: String
  let kind: String
  /// The system re-creates a local edit whose cloud item was deleted
  /// (ADR-0005, CONF-7).
  let deletionConflicted: Bool
}

struct RecordedUpload: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let template: String?
  let parent: String?
  let name: String
  let renames: Bool
  let moves: Bool
  let targetParent: String?
  let targetName: String
  let kind: String
  let path: String?
  /// Finder's base version for a save (ADR-0005).
  let version: SocketItemVersion?
}

struct RecordedModify: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let parent: String?
  let name: String
}

struct RecordedDelete: Sendable, Equatable {
  let id: UUID
  let domain: String
  let item: String
  let recursive: Bool
}

/// One re-import the extension forwarded, with the clone path it handed over
/// (ADR-0003, CONF-12).
struct RecordedReimport: Sendable, Equatable {
  let id: UUID
  let domain: String
  let parent: String?
  let name: String
  let kind: String
  let path: String?
}

final class ManualKumoClock: KumoClock, @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_800_000_000)

  var now: Date {
    lock.lock()
    defer { lock.unlock() }
    return current
  }

  // The clock protocol is async; the limiter only reads `now`.
  // swiftlint:disable:next async_without_await
  func sleep(for _: TimeInterval) async throws {
    // The test clock advances only when a test calls `advance`.
  }

  func advance(by interval: TimeInterval) {
    lock.lock()
    current = current.addingTimeInterval(interval)
    lock.unlock()
  }
}
