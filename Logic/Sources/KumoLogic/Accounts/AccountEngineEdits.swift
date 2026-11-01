import Foundation

extension AccountEngine {
  /// Renames the item, moves it, or both, through this Account's MEGA client.
  /// The answer is the row MEGA's result was written to (ADR-0005, ADR-0012).
  public func changeItem(
    item: ItemIdentifier,
    name: String,
    destination: ItemDestination,
    call: UUID = UUID()
  ) async throws -> StoredItem {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    _ = call
    return try await edits.change(
      item: item, name: name, destination: destination, mega: mega)
  }

  /// Deletes the item: a move to the Rubbish Bin outside it, a permanent
  /// delete inside it (ADR-0005).
  public func deleteItem(
    item: ItemIdentifier,
    recursive: Bool,
    call: UUID = UUID()
  ) async throws {
    guard let mega, record != nil else { throw UploadFailure.notSignedIn }
    _ = call
    try await edits.delete(item: item, recursive: recursive, mega: mega)
  }

  #if KUMO_DEBUG
    /// Rewrites the next change's answer for an item. Kumo Dev's debug socket
    /// uses it for UPLOAD-1 and UPLOAD-2, which need a completion whose name or
    /// parent differs from the one the call asked for. A release build has no
    /// such command and compiles this out.
    public func armNextEdit(
      item: ItemIdentifier,
      name: String?,
      parent: ItemIdentifier?
    ) async {
      await edits.arm(AccountEdits.ArmedEdit(name: name, parent: parent), for: item)
    }
  #endif
}
