@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// What the extension answers for the calls around a deletion: a folder change
/// enumeration the working set carries, and a delete that reaches the app
/// (ADR-0005). Every answer must let the system settle the Drive.
@Suite("Unserved extension calls")
struct UnservedCallTests {
  @Test func aFolderReportsNoChangesUpToTheCurrentAnchor() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let current = try fixture.reader.anchor()

    let anchor = try await fixture.syncAnchor(container: .rootContainer)
    #expect(anchor.rawValue == current.data)

    let enumerator = try fixture.enumerator(for: .rootContainer)
    let recorder = ChangeRecorder()
    enumerator.enumerateChanges?(for: recorder, from: anchor)

    #expect(recorder.error == nil)
    #expect(recorder.anchor?.rawValue == current.data)
    #expect(recorder.moreComing == false)
  }

  @Test func aFolderAnchorFromAnotherEpochExpires() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let current = try fixture.reader.anchor()
    let expired = ItemStoreAnchor(epoch: current.epoch &+ 1, sequence: current.sequence)

    let enumerator = try fixture.enumerator(for: .rootContainer)
    let recorder = ChangeRecorder()
    enumerator.enumerateChanges?(for: recorder, from: NSFileProviderSyncAnchor(expired.data))

    let error = try #require(recorder.error as? NSFileProviderError)
    #expect(error.code == .syncAnchorExpired)
  }

  @Test("MOVE-3: a deletion with no app to take it stays retryable, not rejected")
  func aDeletionWithoutAnAppIsRetryable() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let error = try #require(
      await fixture.delete(NSFileProviderItemIdentifier(fixture.folderIdentifier.hex)))

    let providerError = try #require(error as? NSFileProviderError)
    #expect(providerError.code == .serverUnreachable)
    #expect(providerError.code != .deletionRejected)
  }

  @Test("MOVE-3: a malformed identifier is noSuchItem without a socket call")
  func aMalformedDeleteIdentifierIsRefused() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let error = try #require(await fixture.delete(NSFileProviderItemIdentifier("not-an-item")))
    let providerError = try #require(error as? NSFileProviderError)
    #expect(providerError.code == .noSuchItem)
  }
}
