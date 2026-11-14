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
      // Every exit ends the hold: the publisher's fresh MEGA read, or the
      // deletion of the pending row, is the authority from here.
      if let hold = cloudHolds.removeValue(forKey: item) {
        _ = claims.endHold(hold)
      }
    }
    let reader = ItemStoreReader(url: storeURL)
    guard
      let pending = (try? reader.pendingCloudVersions())?.first(where: {
        $0.identifier == item
      })
    else {
      return
    }
    var delay: TimeInterval = 0.1
    while true {
      if Task.isCancelled { return }
      let copy: StoredItem?
      do {
        copy = try reader.item(item)
      } catch {
        try? await clock.sleep(for: delay)
        delay = min(delay * 2, 5)
        continue
      }
      if copy == nil || copy?.conflictedCopy == false || copy?.inTrash == true {
        break
      }
      let name = await fileProvider.localName(
        driveIdentifier: domainIdentifier, itemIdentifier: item.hex)
      if let name, name != pending.cloudName {
        break
      }
      do {
        try await clock.sleep(for: delay)
      } catch {
        return
      }
      delay = min(delay * 2, 5)
    }
    guard let mega else { return }
    guard let cloud = await latestCloudNode(pending.cloudHandle, mega: mega) else {
      try? ItemStoreWriter(url: storeURL).deletePendingCloudVersion(identifier: item)
      return
    }
    let target = (try? destination(of: cloud, reader: reader)) ?? .parent(nil)
    guard
      let published = try? ItemStoreWriter(url: storeURL).adoptNode(
        cloud, parent: target.parentIdentifier, inTrash: target == .trash)
    else {
      return
    }
    try? ItemStoreWriter(url: storeURL).deletePendingCloudVersion(identifier: item)
    await callbacks.storeDidChange()
    await fileProvider.requestDownloadForItem(
      driveIdentifier: domainIdentifier, itemIdentifier: published.identifier.hex)
    logger?.info(
      "app published the cloud version of a conflict",
      .identifier(item.hex),
      .identifier(published.identifier.hex)
    )
  }

  /// The cloud version's current node: a later Version written while the copy
  /// waited wins, as UPLOAD-7 requires.
  func latestCloudNode(_ handle: MegaHandle, mega: any MegaProtocol) async -> MegaNode? {
    guard var node = try? await mega.node(handle) else { return nil }
    // Each newer Version re-parents the one it replaced, so follow the chain
    // until the node that sits in the folder.
    while let parent = node.parent, let parentNode = try? await mega.node(parent),
      parentNode.kind == .file
    {
      node = parentNode
    }
    return node
  }

  /// Stops the running publications, for shutdown. Their pending rows stay
  /// for the next launch.
  func cancelPublications() {
    for task in publicationTasks.values {
      task.cancel()
    }
    publicationTasks.removeAll()
    // A task cancelled before it ran never reached its own cleanup.
    for hold in cloudHolds.values {
      _ = claims.endHold(hold)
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
