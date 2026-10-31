@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// What the extension answers for the calls Kumo doesn't serve: folder change
/// enumeration, which the working set carries, and deletion, which Kumo
/// doesn't apply on MEGA yet. Both must answer in a way that lets the system
/// settle the Drive.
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

  @Test func aDeletionIsRejectedWithTheItemSoTheSystemPutsItBack() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let identifier = NSFileProviderItemIdentifier(fixture.folderIdentifier.hex)

    let error = try #require(await fixture.delete(identifier))

    let providerError = try #require(error as? NSFileProviderError)
    #expect(providerError.code == .deletionRejected)
    let item = try #require(
      providerError.userInfo[NSFileProviderErrorItemKey] as? any NSFileProviderItem)
    #expect(item.itemIdentifier == identifier)
  }

  @Test func deletingAnItemMEGANoLongerHasSucceeds() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let error = await fixture.delete(
      NSFileProviderItemIdentifier(ItemIdentifier(rawValue: 0xFFFF).hex))

    #expect(error == nil)
  }
}
