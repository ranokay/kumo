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
  /// (UPLOAD-7), then requests its download. It never publishes early: a
  /// second row under a name the local file still holds would collide.
  func publishCloudVersion(item: ItemIdentifier) async {
    defer { publicationTasks[item] = nil }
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
      // A deleted item's publication has nothing to wait for.
      guard let copy = try? reader.item(item), copy.conflictedCopy else {
        try? ItemStoreWriter(url: storeURL).deletePendingCloudVersion(identifier: item)
        return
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
    if let hold = cloudHolds.removeValue(forKey: item) {
      _ = claims.endHold(hold)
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
