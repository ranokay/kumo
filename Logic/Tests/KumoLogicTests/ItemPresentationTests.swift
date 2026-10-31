import Foundation
import KumoLogic
import Testing

@Suite("Item presentation")
struct ItemPresentationTests {
  @Test func contentVersionIsTheCurrentHandle() {
    let item = storedItem(name: "budget.csv", handle: 0xC100)
    let value = ItemPresentation.present(item)

    #expect(value.contentVersion == Data("000000000000c100".utf8))
    #expect(value.identifier == item.identifier.hex)
    #expect(value.parentIdentifier == item.parent?.hex)
  }

  @Test func metadataVersionIsFixedAcrossInstances() {
    let first = ItemPresentation.present(storedItem(name: "budget.csv", handle: 0xC100))
    let second = ItemPresentation.present(storedItem(name: "budget.csv", handle: 0xC100))

    #expect(first.metadataVersion == second.metadataVersion)
    #expect(
      first.metadataVersion
        == ItemPresentation.metadataVersion(
          name: "budget.csv",
          parent: "00000000000000b1",
          creationDate: Date(timeIntervalSince1970: 1_792_118_600),
          modificationDate: Date(timeIntervalSince1970: 1_792_118_555)
        ))
  }

  /// The digest is a worked example from outside the code: `shasum -a 256`
  /// over `kumo-item-metadata-v1\nbudget.csv\0<parent>\0<created>\0<modified>`.
  @Test func metadataVersionMatchesAKnownDigest() {
    let presented = ItemPresentation.present(storedItem(name: "budget.csv", handle: 0xC100))
    let hex = presented.metadataVersion.map { String(format: "%02x", $0) }.joined()

    #expect(hex == "4a76e259aa0c5d6b9f3ad32785772104bc4e466efeb67e18fcc2c1dcef2ecd63")
  }

  @Test func metadataVersionChangesWithEveryFieldFinderReads() {
    let base = ItemPresentation.present(storedItem(name: "budget.csv", handle: 0xC100))

    let renamed = ItemPresentation.present(storedItem(name: "budget-2.csv", handle: 0xC100))
    #expect(renamed.metadataVersion != base.metadataVersion)

    let moved = ItemPresentation.present(
      storedItem(name: "budget.csv", handle: 0xC100, parent: ItemIdentifier(rawValue: 0xB2))
    )
    #expect(moved.metadataVersion != base.metadataVersion)

    let created = ItemPresentation.present(
      storedItem(name: "budget.csv", handle: 0xC100, created: 1_792_118_700)
    )
    #expect(created.metadataVersion != base.metadataVersion)

    let modified = ItemPresentation.present(
      storedItem(name: "budget.csv", handle: 0xC100, modified: 1_792_118_650)
    )
    #expect(modified.metadataVersion != base.metadataVersion)
  }

  @Test func foldersUseTheirCreationDateAsModificationDate() {
    let folder = ItemPresentation.present(
      storedItem(name: "Documents", handle: 0xB100, kind: .folder, size: nil, modified: nil))

    #expect(folder.contentModificationDate == Date(timeIntervalSince1970: 1_792_118_600))
  }

  @Test func foldersReportNoSizeAndFilesKeepTheirs() {
    let folder = ItemPresentation.present(
      storedItem(name: "Documents", handle: 0xB100, kind: .folder, size: nil))
    let file = ItemPresentation.present(
      storedItem(name: "budget.csv", handle: 0xC100, size: 76))

    #expect(folder.documentSize == nil)
    #expect(folder.kind == .folder)
    #expect(file.documentSize == 76)
  }

  private func storedItem(
    name: String,
    handle: UInt64,
    kind: MegaNodeKind = .file,
    parent: ItemIdentifier = ItemIdentifier(rawValue: 0xB1),
    size: Int64? = 76,
    created: TimeInterval = 1_792_118_600,
    modified: TimeInterval? = 1_792_118_555
  ) -> StoredItem {
    StoredItem(
      identifier: ItemIdentifier(rawValue: 0xD1),
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: size,
      creationDate: Date(timeIntervalSince1970: created),
      modificationDate: modified.map(Date.init(timeIntervalSince1970:)),
      fingerprint: nil,
      sequence: 1
    )
  }
}
