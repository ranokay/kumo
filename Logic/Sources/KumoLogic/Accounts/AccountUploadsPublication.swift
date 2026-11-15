import Foundation

extension AccountUploads {
  // MARK: The cloud version's publication

  /// Starts the wait for the copy's rename, or joins the one already running.
  func schedulePublication(item: ItemIdentifier) {
    guard publicationTasks[item] == nil else { return }
    publicationTasks[item] = Task { [weak self] in
      await self?.publishCloudVersion(item: item)
    }
  }

  /// Publishes the cloud version once the copy's rename reached the disk
  /// (UPLOAD-7), then requests its download. It never publishes early while
  /// the copy's file still holds the cloud version's name; a copy that is gone
  /// or in the Trash cannot collide, so its cloud version publishes at once.
  func publishCloudVersion(item: ItemIdentifier) async {
    defer {
      publicationTasks[item] = nil
      // Every exit ends the hold. Its held changes go back to the applier, so
      // one that arrived between the fresh read and here is never lost.
      if let hold = cloudHolds.removeValue(forKey: item) {
        let held = claims.endHold(hold)
        callbacks.releaseHeld(held)
      }
    }
    let reader = ItemStoreReader(url: storeURL)
    guard
      let pending = (try? reader.pendingCloudVersions())?.first(where: {
        $0.identifier == item
      }),
      await waitForCopyRename(item: item, pending: pending, reader: reader),
      let mega
    else {
      return
    }
    await publishResolved(item: item, pending: pending, reader: reader, mega: mega)
  }

  /// Waits until the copy's file no longer holds the cloud version's name. A
  /// copy that is gone or in the Trash cannot collide, so it answers at once.
  /// A cancelled publication answers false.
  func waitForCopyRename(
    item: ItemIdentifier,
    pending: PendingCloudVersion,
    reader: ItemStoreReader
  ) async -> Bool {
    var delay: TimeInterval = 0.1
    while true {
      if Task.isCancelled { return false }
      let copy: StoredItem?
      do {
        copy = try reader.item(item)
      } catch {
        try? await clock.sleep(for: delay)
        delay = min(delay * 2, 5)
        continue
      }
      if copy == nil || copy?.conflictedCopy == false || copy?.inTrash == true {
        return true
      }
      let name = await fileProvider.localName(
        driveIdentifier: domainIdentifier, itemIdentifier: item.hex)
      if let name, name != pending.cloudName {
        return true
      }
      do {
        try await clock.sleep(for: delay)
      } catch {
        return false
      }
      delay = min(delay * 2, 5)
    }
  }

  /// Resolves the pending version and writes its row. A read that fails for
  /// another reason keeps the pending row: it is not a gone cloud version, and
  /// the next attempt or launch publishes it.
  func publishResolved(
    item: ItemIdentifier,
    pending: PendingCloudVersion,
    reader: ItemStoreReader,
    mega: any MegaProtocol
  ) async {
    var attempt = 0
    while true {
      if Task.isCancelled { return }
      switch await resolveCloudVersion(pending, mega: mega) {
      case .gone:
        try? ItemStoreWriter(url: storeURL).deletePendingCloudVersion(identifier: item)
        return
      case .retry:
        attempt += 1
        guard attempt < 5 else { return }
        do {
          try await clock.sleep(for: min(pow(2, TimeInterval(attempt)), 30))
        } catch {
          return
        }
      case .node(let cloud):
        await publish(cloud, item: item, reader: reader, mega: mega)
        return
      }
    }
  }

  /// Writes the resolved cloud version's rows and requests their download. A
  /// package's tree comes in whole: its folder and then each descendant, each
  /// with the identifier the store mints for it (ADR-0005, CONF-9). A tree that
  /// cannot be walked or adopted in full keeps its pending row, so the next
  /// launch publishes the whole package instead of half of it.
  func publish(
    _ cloud: MegaNode,
    item: ItemIdentifier,
    reader: ItemStoreReader,
    mega: any MegaProtocol
  ) async {
    let target = (try? destination(of: cloud, reader: reader)) ?? .parent(nil)
    guard
      let root = try? ItemStoreWriter(url: storeURL).adoptNode(
        cloud, parent: target.parentIdentifier, inTrash: target == .trash),
      let tree = try? await megaTree(below: cloud.handle, mega: mega)
    else {
      logger?.error(
        "app could not publish the cloud version of a conflict",
        .identifier(item.hex))
      return
    }
    var downloads: [ItemIdentifier] = cloud.kind == .file ? [root.identifier] : []
    var identifiers: [MegaHandle: ItemIdentifier] = [cloud.handle: root.identifier]
    var complete = true
    for walked in tree {
      guard let parent = walked.node.parent, let identifier = identifiers[parent],
        let row = try? ItemStoreWriter(url: storeURL).adoptNode(
          walked.node, parent: identifier)
      else {
        complete = false
        continue
      }
      identifiers[walked.node.handle] = row.identifier
      if walked.node.kind == .file {
        downloads.append(row.identifier)
      }
    }
    guard complete else {
      // The rows written so far stay; the pending row makes the next launch
      // adopt the rest, and adopting a row again is a no-op.
      logger?.error(
        "app could not publish the whole cloud package",
        .identifier(item.hex))
      return
    }
    try? ItemStoreWriter(url: storeURL).deletePendingCloudVersion(identifier: item)
    await callbacks.storeDidChange()
    for download in downloads {
      await fileProvider.requestDownloadForItem(
        driveIdentifier: domainIdentifier, itemIdentifier: download.hex)
    }
    logger?.info(
      "app published the cloud version of a conflict",
      .identifier(item.hex),
      .identifier(root.identifier.hex)
    )
  }

  /// What the pending cloud version resolves to now.
  enum CloudResolution: Sendable {
    case node(MegaNode)
    case gone
    /// A read failed; the pending row stays for another attempt.
    case retry
  }

  /// The cloud version's current node. With versioning under way, a later
  /// Version written while the copy waited wins (UPLOAD-7). With versioning
  /// off the pending node is gone and the file under the recorded name is the
  /// replacement. A read that fails for any reason but `nodeNotFound` is
  /// retried, never treated as a deletion.
  func resolveCloudVersion(
    _ pending: PendingCloudVersion,
    mega: any MegaProtocol
  ) async -> CloudResolution {
    var node: MegaNode?
    do {
      node = try await mega.node(pending.cloudHandle)
    } catch MegaError.nodeNotFound {
      node = nil
    } catch {
      return .retry
    }
    if node == nil {
      do {
        let children = try await mega.children(of: pending.cloudParent)
        node = children.first {
          $0.kind == .file && MacName.isSame($0.name, pending.cloudName)
        }
      } catch MegaError.nodeNotFound {
        return .gone
      } catch {
        return .retry
      }
    }
    guard var current = node else { return .gone }
    // Each newer Version re-parents the one it replaced, so follow the chain
    // until the node that sits in the folder.
    while let parent = current.parent {
      let parentNode: MegaNode
      do {
        parentNode = try await mega.node(parent)
      } catch MegaError.nodeNotFound {
        break
      } catch {
        return .retry
      }
      guard parentNode.kind == .file else { break }
      current = parentNode
    }
    return .node(current)
  }

  /// Stops the running publications, for shutdown. Their pending rows stay
  /// for the next launch.
  func cancelPublications() {
    for task in publicationTasks.values {
      task.cancel()
    }
    publicationTasks.removeAll()
    // A task cancelled before it ran never reached its own cleanup; its held
    // changes still belong to the feed.
    for hold in cloudHolds.values {
      let held = claims.endHold(hold)
      callbacks.releaseHeld(held)
    }
    cloudHolds.removeAll()
  }

  /// Restarts every pending publication after a launch; each one waits for the
  /// rename again before it writes anything.
  func resumePendingCloudVersions() {
    let pending = (try? ItemStoreReader(url: storeURL).pendingCloudVersions()) ?? []
    for version in pending {
      schedulePublication(item: version.identifier)
    }
  }

  /// Deletes the staged nodes no edit can claim any more (UPLOAD-19).
  func cleanupStaging(mega: any MegaProtocol) async {
    await staging.cleanup(mega: mega, now: clock.now)
  }

}
