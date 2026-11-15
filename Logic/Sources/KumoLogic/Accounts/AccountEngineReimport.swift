import Foundation

/// What a `.mayAlreadyExist` create should answer (ADR-0003, CONF-12).
public enum ReimportOutcome: Sendable, Equatable {
  /// The store has no row for the item, so the call creates it the ordinary
  /// way. An edit on MEGA, or a file the Mac made while the store was lost, is
  /// new to the store and none of its bytes are discarded (ADR-0005).
  case newItem
  /// The item on disk is this row of the rebuilt store, which the system adopts.
  /// `fetchContent` tells it to fetch the cloud version's contents, because the
  /// file on disk holds an older Version.
  case matched(row: StoredItem, fetchContent: Bool)

  /// The row the answer names, for a caller that only needs it.
  public var row: StoredItem? {
    if case .matched(let row, _) = self { return row }
    return nil
  }

  /// Whether the system must fetch the item's contents.
  public var fetchContent: Bool {
    if case .matched(_, let fetchContent) = self { return fetchContent }
    return false
  }
}

extension AccountEngine {
  /// Matches one item the system is re-offering to a row of the rebuilt store by
  /// parent and filename, and says what its call must answer (ADR-0003,
  /// CONF-12).
  ///
  /// A re-import carries no base version, so the file's fingerprint decides:
  /// equal to the current Version is in sync, equal to an older Version means
  /// the cloud version replaces it, and equal to none is the Mac's own edit,
  /// which the existing conflict path renames into a Conflicted copy (ADR-0005).
  public func reimport(
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stagedPath: URL?,
    inTrash: Bool = false
  ) async throws -> ReimportOutcome {
    guard let mega, record != nil else { throw MegaError.notSignedIn }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    if inTrash {
      // A Trash item is a direct child of the Rubbish Bin, so the call has no
      // parent identifier of the Drive's kind. Its row is matched by name among
      // the rows in the Trash, and only when the store holds exactly one.
      let named = try reader.rows(named: name, kind: kind, inTrash: true)
      guard let found = named.first, named.count == 1 else {
        guard named.isEmpty else { throw UploadFailure.busy }
        return .newItem
      }
      logger?.info(
        "app matched a re-imported Trash item to a row",
        .name(name),
        .identifier(found.identifier.hex)
      )
      return .matched(row: found, fetchContent: false)
    }
    let row: StoredItem
    if let parent, (try? reader.knows(parent)) == false {
      // The call names a parent this store never minted, so fileproviderd still
      // holds a folder from the store it replaced. The item is matched by name
      // and kind instead, and only when the store holds exactly one of them: a
      // duplicate would be worse than a retry (ADR-0003, CONF-12).
      let named = try reader.rows(named: name, kind: kind)
      guard let found = named.first, named.count == 1 else {
        guard named.isEmpty else { throw UploadFailure.busy }
        return .newItem
      }
      logger?.warning(
        "app matched a re-import by name",
        .name(name),
        .identifier(parent.hex)
      )
      row = found
    } else {
      guard let found = try reader.item(named: name, parent: parent), found.kind == kind else {
        return .newItem
      }
      row = found
    }
    logger?.info(
      "app matched a re-import to a row",
      .name(name),
      .identifier(row.identifier.hex),
      .flag(row.parent == parent)
    )
    // A folder, or a file whose bytes are not on disk: the row stands, and there
    // is nothing to compare.
    guard kind == .file, let stagedPath else {
      return .matched(row: row, fetchContent: false)
    }
    let local = try? await mega.fingerprint(of: stagedPath)
    if let local, let current = row.fingerprint, current == local {
      logger?.info("app found a re-imported file in sync", .name(name))
      return .matched(row: row, fetchContent: false)
    }
    if let local, let versions = try? await mega.versions(of: row.handle),
      versions.dropFirst().contains(where: { $0.fingerprint == local })
    {
      // The file on disk holds an older Version, so it is stale, not edited.
      logger?.info("app found a re-imported file stale", .name(name))
      return .matched(row: row, fetchContent: true)
    }
    // The Mac's bytes match no Version, so they are its own edit. The copy
    // keeps them under a Conflicted-copy name and the cloud version stays under
    // the item's name (ADR-0005).
    let committed = try await adoptReimportedEdit(
      row: row, name: name, stagedPath: stagedPath, mega: mega)
    return .matched(row: committed, fetchContent: false)
  }

  /// Uploads the Mac's edited bytes through the ordinary save path: the staging
  /// folder, the second check, and the copy that becomes the Conflicted copy.
  private func adoptReimportedEdit(
    row: StoredItem,
    name: String,
    stagedPath: URL,
    mega: any MegaProtocol
  ) async throws -> StoredItem {
    let staged =
      uploadStagingDirectory
      .appendingPathComponent(domainIdentifier, isDirectory: true)
      .appendingPathComponent(row.identifier.hex)
    try FileCloner.replaceClone(from: stagedPath, to: staged)
    let outcome = try await uploads.upload(
      AccountUploads.UploadRequest(
        item: row.identifier,
        template: nil,
        parent: row.parent,
        name: name,
        renames: false,
        moves: false,
        kind: .file,
        stagedPath: staged,
        reimport: true,
        call: UUID()
      ),
      mega: mega
    ) { _ in
      // A re-import has no Finder call drawing this transfer's progress.
    }
    return outcome.row
  }
}
