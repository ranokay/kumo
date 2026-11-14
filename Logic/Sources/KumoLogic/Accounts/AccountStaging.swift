import Foundation

/// The Account's one staging folder. A content edit uploads its clone there
/// under a reserved name, the second conflict check runs, and a server-side
/// copy commits the edit into the item's folder (ADR-0012). Staged nodes are
/// never items: the store, its journal, enumeration and search never see the
/// folder or anything below it.
public actor AccountStaging {
  /// The folder's name at the Account root. A rename keeps the stored handle,
  /// so the folder is found again under whatever name it now has.
  public static let folderName = "Kumo Staging"
  /// The suffix every staged node's name ends in. Cleanup deletes only names
  /// with it, so a folder Kumo adopts can never lose a user's file.
  public static let stagedSuffix = ".kumo-staging"
  /// A staged node no record names is deleted after this long.
  public static let orphanLifetime: TimeInterval = 24 * 60 * 60

  /// The name a staging folder may have: the plain one, or the numbered one
  /// Kumo makes when the plain name is a user's folder.
  public static func isFolderName(_ name: String) -> Bool {
    name == folderName || name.hasPrefix("\(folderName) ")
  }

  private let storeURL: URL
  private let logger: KumoLogger?
  private var cached: MegaHandle?

  init(storeURL: URL, logger: KumoLogger?) {
    self.storeURL = storeURL
    self.logger = logger
  }

  /// The staging folder's handle for a new sign-in, where the store does not
  /// exist yet: find it by name at the root, or create it. The caller records
  /// the handle once the full fetch wrote the store.
  func findOrCreate(mega: any MegaProtocol, root: MegaHandle) async throws -> MegaHandle {
    if let found = try await folder(in: mega, root: root) {
      cached = found.handle
      return found.handle
    }
    let created = try await createFolder(mega: mega, root: root)
    cached = created.handle
    logger?.info("app created the staging folder", .identifier(created.handle.hex))
    return created.handle
  }

  /// The staging folder's handle, repaired if the user deleted or renamed it.
  /// A renamed folder keeps its handle; a deleted one is found by name or
  /// created again, and the new handle replaces the old one in the store.
  func ensure(mega: any MegaProtocol, root: MegaHandle? = nil) async throws -> MegaHandle {
    let reader = ItemStoreReader(url: storeURL)
    let stored = cached ?? ((try? reader.stagingHandle()) ?? nil)
    if let stored, let node = try? await mega.node(stored), node.kind == .folder {
      cached = stored
      return stored
    }
    let rootHandle: MegaHandle
    if let root {
      rootHandle = root
    } else if let storedRoot = try? reader.rootHandle() {
      rootHandle = storedRoot
    } else {
      rootHandle = try await mega.rootNode().handle
    }
    let handle: MegaHandle
    if let found = try await folder(in: mega, root: rootHandle) {
      handle = found.handle
    } else {
      handle = try await createFolder(mega: mega, root: rootHandle).handle
      logger?.info("app recreated the staging folder", .identifier(handle.hex))
    }
    cached = handle
    try? ItemStoreWriter(url: storeURL).setStagingHandle(handle)
    return handle
  }

  /// Deletes forever the staged nodes no edit needs any more: a committed
  /// edit's node, one a newer save of the same item superseded, and one no
  /// record names that is older than 24 hours. A staged node an unfinished
  /// record still names stays, because a retry can claim it.
  func cleanup(mega: any MegaProtocol, now: Date) async {
    let reader = ItemStoreReader(url: storeURL)
    guard let edits = try? reader.stagedEdits(),
      !edits.isEmpty || (try? reader.stagingHandle()) != nil
    else {
      return
    }
    for edit in Self.deletable(edits) {
      guard let handle = edit.stagedHandle else {
        try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: edit.name)
        continue
      }
      do {
        try await mega.remove(handle)
      } catch MegaError.nodeNotFound {
        // Already gone; the record goes either way.
      } catch {
        logger?.error("app could not delete a staged node", .error(error))
        continue
      }
      try? ItemStoreWriter(url: storeURL).deleteStagedEdit(name: edit.name)
      logger?.info("app deleted a staged node", .identifier(handle.hex))
    }

    guard let staging = (try? reader.stagingHandle()) ?? nil,
      let children = try? await mega.children(of: staging)
    else {
      return
    }
    let live = try? reader.stagedEdits()
    let known = Set((live ?? []).map(\.name))
    for child in children
    where child.kind == .file && child.name.hasSuffix(Self.stagedSuffix)
      && !known.contains(child.name)
    {
      guard now.timeIntervalSince(child.creationDate) >= Self.orphanLifetime else { continue }
      do {
        try await mega.remove(child.handle)
        logger?.info("app deleted an orphaned staged node", .identifier(child.handle.hex))
      } catch MegaError.nodeNotFound {
        continue
      } catch {
        logger?.error("app could not delete an orphaned staged node", .error(error))
      }
    }
  }

  /// The records whose nodes no edit can claim: committed, or replaced by a
  /// newer save of the same item.
  static func deletable(_ edits: [StagedEdit]) -> [StagedEdit] {
    let newest: [ItemIdentifier: Date] = edits.reduce(into: [:]) { result, edit in
      if let current = result[edit.identifier], current >= edit.createdAt { return }
      result[edit.identifier] = edit.createdAt
    }
    return edits.filter { edit in
      if edit.committed { return true }
      guard let latest = newest[edit.identifier] else { return false }
      return edit.createdAt < latest
    }
  }

  /// A folder at the root Kumo may use as staging: the plain name, or the
  /// numbered one, and holding nothing but staged files. A same-named user
  /// folder with other content is never adopted.
  private func folder(
    in mega: any MegaProtocol,
    root: MegaHandle
  ) async throws -> MegaNode? {
    let folders = try await mega.children(of: root).filter {
      $0.kind == .folder && Self.isFolderName($0.name)
    }
    for candidate in folders {
      let children = try await mega.children(of: candidate.handle)
      if children.allSatisfy({ $0.kind == .file && $0.name.hasSuffix(Self.stagedSuffix) }) {
        return candidate
      }
    }
    return nil
  }

  /// A fresh staging folder whose name cannot be a user folder: the plain name
  /// when it is free, otherwise one with a short random suffix.
  private func createFolder(
    mega: any MegaProtocol,
    root: MegaHandle
  ) async throws -> MegaNode {
    let taken = try await mega.children(of: root).contains {
      $0.kind == .folder && $0.name == Self.folderName
    }
    guard taken else {
      return try await mega.createFolder(named: Self.folderName, in: root)
    }
    let suffix = String(UUID().uuidString.prefix(8)).lowercased()
    return try await mega.createFolder(
      named: "\(Self.folderName) \(suffix)", in: root)
  }
}
