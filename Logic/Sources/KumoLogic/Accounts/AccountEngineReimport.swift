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
  /// How the Mac's bytes compare with the row's Version chain (ADR-0005,
  /// CONF-12).
  enum FingerprintMatch: Sendable, Equatable {
    /// The bytes are the row's current Version.
    case current
    /// The bytes are one of the row's older Versions.
    case older
    /// The bytes are no Version of the row: the Mac's own edit.
    case none
  }

  /// Matches one item the system is re-offering to a row of the rebuilt store by
  /// parent and filename, and says what its call must answer (ADR-0003,
  /// CONF-12).
  ///
  /// A re-import carries no base version, so the file's fingerprint decides:
  /// equal to the current Version is in sync, equal to an older Version means
  /// the cloud version replaces it, and equal to none is the Mac's own edit,
  /// which the existing conflict path renames into a Conflicted copy (ADR-0005).
  /// A read that fails makes no decision at all: the call fails retryably, so a
  /// network error can never turn an in-sync file into a Conflicted copy.
  public func reimport(
    parent: ItemIdentifier?,
    name: String,
    kind: MegaNodeKind,
    stagedPath: URL?,
    inTrash: Bool = false
  ) async throws -> ReimportOutcome {
    guard let mega, record != nil else { throw MegaError.notSignedIn }
    let reader = ItemStoreReader(url: storeURL(for: domainIdentifier))
    let row: StoredItem
    if inTrash {
      // A Trash item is a direct child of the Rubbish Bin, so the call has no
      // parent identifier of the Drive's kind. Its row is matched by name among
      // the rows in the Trash, and only when the store holds exactly one. The
      // bytes then decide like any other item's: a Trash file can be
      // materialized, and an edit to it must not be lost (CONF-12).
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
      row = found
    } else if let parent, (try? reader.knows(parent)) == false {
      // The call names a parent this store never minted, so fileproviderd still
      // holds a folder from the store it replaced, and without the folder only
      // the bytes can prove which row the item is. A folder, a dataless file, an
      // ambiguous name and bytes no Version holds all retry, so the file is
      // never adopted by a row in another folder (ADR-0003, CONF-12).
      guard kind == .file, let stagedPath else { throw UploadFailure.serverUnreachable }
      let named = try reader.rows(named: name, kind: kind)
      guard let found = named.first, named.count == 1 else {
        throw UploadFailure.serverUnreachable
      }
      guard try await fingerprintMatch(row: found, stagedPath: stagedPath, mega: mega) != .none
      else {
        throw UploadFailure.serverUnreachable
      }
      logger?.warning(
        "app matched a re-import by its bytes",
        .name(name),
        .identifier(found.identifier.hex)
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
    switch try await fingerprintMatch(row: row, stagedPath: stagedPath, mega: mega) {
    case .current:
      logger?.info("app found a re-imported file in sync", .name(name))
      return .matched(row: row, fetchContent: false)
    case .older:
      // The file on disk holds an older Version, so it is stale, not edited.
      logger?.info("app found a re-imported file stale", .name(name))
      return .matched(row: row, fetchContent: true)
    case .none:
      // The Mac's bytes match no Version, so they are its own edit. The copy
      // keeps them under a Conflicted-copy name and the cloud version stays
      // under the item's name (ADR-0005).
      let committed = try await adoptReimportedEdit(
        row: row, name: name, stagedPath: stagedPath, mega: mega)
      return .matched(row: committed, fetchContent: false)
    }
  }

  /// Whether the Mac's bytes are the row's current Version, an older one, or
  /// neither. A fingerprint or Version-chain read that fails throws retryably:
  /// it must never decide that the file is an edit (CONF-12).
  func fingerprintMatch(
    row: StoredItem,
    stagedPath: URL,
    mega: any MegaProtocol
  ) async throws -> FingerprintMatch {
    let local: String
    do {
      local = try await mega.fingerprint(of: stagedPath)
    } catch {
      logger?.error(
        "app could not fingerprint a re-imported file", .name(row.name), .error(error))
      throw UploadFailure.serverUnreachable
    }
    if let current = row.fingerprint, current == local {
      return .current
    }
    // With versioning off there is no chain to trust: a Version MEGA kept from
    // before the setting changed is still listed, and those bytes are the Mac's
    // own edit now, so any fingerprint other than the current one is a conflict
    // (ADR-0005, CONF-12).
    let versioning: Bool
    do {
      versioning = try await mega.fileVersioning()
    } catch {
      logger?.error(
        "app could not read the Account's versioning setting",
        .name(row.name),
        .error(error)
      )
      throw UploadFailure.serverUnreachable
    }
    guard versioning else { return .none }
    let versions: [MegaNode]
    do {
      versions = try await mega.versions(of: row.handle)
    } catch {
      logger?.error(
        "app could not read a re-imported file's Versions", .name(row.name), .error(error))
      throw UploadFailure.serverUnreachable
    }
    return versions.dropFirst().contains { $0.fingerprint == local } ? .older : .none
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
