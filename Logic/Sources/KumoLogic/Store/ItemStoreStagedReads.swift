import Foundation

/// The read side of the staged edits and pending publications, which the app
/// reads to hold their nodes out of the store and to resume a publication.
extension ItemStoreReader {
  public func stagedEdit(identifier: ItemIdentifier) throws -> StagedEdit? {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.newest(identifier: identifier, in: handle)
  }

  public func stagedEdit(name: String) throws -> StagedEdit? {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.find(name: name, in: handle)
  }

  public func stagedEdits() throws -> [StagedEdit] {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.all(in: handle)
  }

  /// The staged nodes the feed must never publish.
  public func stagedHandles() throws -> Set<MegaHandle> {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.handles(in: handle)
  }

  public func pendingCloudVersions() throws -> [PendingCloudVersion] {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.pending(in: handle)
  }

  /// The nodes the pending publications keep out of the store until the copy's
  /// rename lands (UPLOAD-7).
  public func pendingCloudHold() throws -> PendingCloudHold {
    let pending = try pendingCloudVersions()
    guard !pending.isEmpty else { return .none }
    return PendingCloudHold(
      handles: Set(pending.map(\.cloudHandle)),
      versions: pending.map {
        PendingCloudHold.PendingCloudName(parent: $0.cloudParent, name: $0.cloudName)
      })
  }

  /// Whether the item's current content version came from Kumo's own upload.
  public func isOwnVersion(
    identifier: ItemIdentifier,
    handle nodeHandle: MegaHandle
  ) throws -> Bool {
    let handle = try open()
    defer { ItemStoreDatabase.close(handle) }
    return try ItemStoreStagedEdits.isOwnVersion(
      identifier: identifier, handle: nodeHandle, in: handle)
  }

  public func stagingHandle() throws -> MegaHandle? {
    try metadataHandle(key: "staging_handle")
  }
}
