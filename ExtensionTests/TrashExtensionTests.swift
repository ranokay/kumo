@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Testing

/// MOVE-2's extension half: the Trash container lists the Rubbish Bin's direct
/// children, the working set names the Trash as their parent, and the container
/// itself takes sub-items (ADR-0005).
@Suite("Extension trash")
struct TrashExtensionTests {
  @Test("MOVE-2: the Trash enumerator lists the Rubbish Bin's direct children")
  func theTrashListsTheRubbishBin() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let enumerator = try fixture.enumerator(for: .trashContainer)
    #expect(enumerator is StoreEnumerator)
    let listed = try fixture.list(
      container: .trashContainer,
      startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data)
    )
    #expect(listed.items == ["trashed.txt"])
  }

  @Test("MOVE-2: a trashed item's parent is the Trash container in the working set")
  func aTrashedItemShowsTheTrash() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let item = try await fixture.lookup(
      NSFileProviderItemIdentifier(fixture.trashedIdentifier.hex))
    #expect(item.parentItemIdentifier == .trashContainer)
    #expect(item.filename == "trashed.txt")
    let capabilities = try #require(item as? FileProviderItem).capabilities
    #expect(
      capabilities.contains(.allowsTrashing),
      "Finder gates File > Put Back on allowsTrashing")
    #expect(capabilities.contains(.allowsDeleting))
  }

  @Test("MOVE-2: the Trash container allows adding sub-items and writing")
  func theTrashContainerIsWritable() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }

    let item = try await fixture.lookup(.trashContainer)
    #expect(item.itemIdentifier == .trashContainer)
    #expect(item.contentType == .folder)
    let capabilities = try #require(item as? FileProviderItem).capabilities
    #expect(capabilities.contains(.allowsAddingSubItems))
    #expect(capabilities.contains(.allowsWriting))
  }

}
