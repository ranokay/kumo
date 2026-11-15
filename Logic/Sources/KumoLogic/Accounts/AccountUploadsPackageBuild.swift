import Foundation

/// Building a package's Conflicted copy on MEGA, and pairing the tree it made
/// back to the package's rows (ADR-0005, CONF-9). The resolution in
/// `AccountUploadsPackage.swift` decides, claims and writes; this stage only
/// reads MEGA and narrows each file's source.
extension AccountUploads {
  /// One node MEGA holds below a root, and where it sits.
  struct WalkedNode: Sendable {
    let node: MegaNode
    let path: [String]
  }

  /// The rows the copy writes, and the rows with no source at all.
  struct PackageWrite: Sendable {
    let rows: [PackageCopyRow]
    let dropped: [ItemIdentifier]
  }

  /// The nodes MEGA holds below a root, breadth-first, with their relative
  /// paths. The copy's pairing and the cloud package's publication both read the
  /// tree this way, so neither decides folder-ness on its own.
  func megaTree(
    below root: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> [WalkedNode] {
    var nodes: [WalkedNode] = []
    var frontier: [(MegaHandle, [String])] = [(root, [])]
    while let (folder, path) = frontier.popLast() {
      for child in try await mega.children(of: folder) {
        let childPath = path + [child.name]
        nodes.append(WalkedNode(node: child, path: childPath))
        if child.kind == .folder {
          frontier.append((child.handle, childPath))
        }
      }
    }
    return nodes
  }

  func buildCopy(
    entries: [PackageEntry],
    package: StoredItem,
    root: MegaNode,
    edited: [ItemIdentifier: MegaNode],
    mega: any MegaProtocol
  ) async throws -> [ItemIdentifier: MegaNode] {
    var built: [ItemIdentifier: MegaNode] = [package.identifier: root]
    var sources: [ItemIdentifier: MegaHandle] = [package.identifier: package.handle]
    for entry in entries.sorted(by: { $0.depth < $1.depth }) {
      guard let parent = entry.row.parent,
        let parentNode = built[parent], let sourceParent = sources[parent]
      else { continue }
      let node: MegaNode
      if entry.row.kind == .folder {
        node = try await mega.createFolder(named: entry.row.name, in: parentNode.handle)
        sources[entry.row.identifier] = entry.row.handle
      } else if let staged = edited[entry.row.identifier] {
        node = try await mega.copy(
          staged.handle, to: parentNode.handle, as: entry.row.name)
      } else if let source = try await contentVersion(
        of: entry.row, in: sourceParent, mega: mega)
      {
        node = try await mega.copy(source.handle, to: parentNode.handle, as: entry.row.name)
      } else {
        // MEGA has neither the row's node nor a file of that name, so the copy
        // has no source for it: its row goes rather than blocking the whole
        // resolution (ADR-0005). A read that fails for another reason is thrown
        // above and the system's retry runs the resolution again.
        continue
      }
      built[entry.row.identifier] = node
      try? ItemStoreWriter(url: storeURL).recordPackageCopy(
        identifier: package.identifier,
        node: PackageCopyNode(handle: node.handle, depth: entry.depth))
    }
    return built
  }

  /// The node whose content the Mac's row holds. A node MEGA deleted is
  /// replaced by the file under the row's name in its folder, because a Version
  /// with versioning off removes the old node and keeps the file (ADR-0005,
  /// `src/file.cpp:494-506`). It answers nil only when MEGA has neither, and a
  /// read that fails any other way is thrown: a transient error must never read
  /// as a deleted file and drop it from the copy.
  private func contentVersion(
    of row: StoredItem,
    in parent: MegaHandle,
    mega: any MegaProtocol
  ) async throws -> MegaNode? {
    do {
      return try await mega.node(row.handle)
    } catch MegaError.nodeNotFound {
      // The row's node is gone; the file under its name may still be here.
    }
    do {
      let children = try await mega.children(of: parent)
      return children.first {
        $0.kind == .file && MacName.isSame($0.name, row.name)
      }
    } catch MegaError.nodeNotFound {
      return nil
    }
  }

  /// The rows the copy takes, paired with the package's rows by relative path so
  /// every item keeps its identifier (ADR-0003, CONF-9).
  func packageRows(
    entries: [PackageEntry],
    package: StoredItem,
    root: MegaNode,
    mega: any MegaProtocol
  ) async throws -> PackageWrite {
    let built = try await megaTree(below: root.handle, mega: mega)
    let destination = built.map {
      TreePairing.Item(path: $0.path, kind: $0.node.kind, fingerprint: $0.node.fingerprint)
    }
    let source = entries.map {
      TreePairing.Item(
        path: $0.path, kind: $0.row.kind, fingerprint: $0.row.fingerprint)
    }
    let pairs = TreePairing.pairs(source: source, destination: destination)
    var rows = [
      PackageCopyRow(
        identifier: package.identifier, node: root, parent: package.parent,
        conflictedCopy: true)
    ]
    var paired: Set<ItemIdentifier> = []
    for (index, match) in pairs.enumerated() {
      guard let match else { continue }
      let entry = entries[match]
      rows.append(
        PackageCopyRow(
          identifier: entry.row.identifier, node: built[index].node,
          parent: entry.row.parent,
          // A file whose copy holds the bytes its row already had keeps the
          // content version Finder has, so the system never fetches it again.
          // Two unknown fingerprints prove nothing, so they never keep it.
          keepsContentVersion: entry.row.kind == .file
            && entry.row.fingerprint != nil
            && built[index].node.fingerprint == entry.row.fingerprint))
      paired.insert(entry.row.identifier)
    }
    let dropped = entries.filter {
      $0.row.kind == .file && !paired.contains($0.row.identifier)
    }.map(\.row.identifier)
    return PackageWrite(rows: rows, dropped: dropped)
  }
}
