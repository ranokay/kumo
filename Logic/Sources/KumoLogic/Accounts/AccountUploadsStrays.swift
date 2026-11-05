import Foundation

/// The 24-hour rule for a new file no call picked up (ADR-0012). Edits always
/// get a later call, so only creations stray.
extension AccountUploads {
  func scheduleStraySweep(item: ItemIdentifier, mega: any MegaProtocol) {
    guard strayTasks[item] == nil,
      let marker = try? ItemStoreReader(url: storeURL).unclaimedUpload(identifier: item),
      marker.isCreation
    else {
      return
    }
    let due = marker.completedAt.addingTimeInterval(Self.strayLifetime)
    strayTasks[item] = Task { [weak self] in
      guard let self else { return }
      let wait = due.timeIntervalSince(self.clock.now)
      try? await self.clock.sleep(for: max(wait, 0))
      await self.sweepStrays(mega: mega)
    }
  }

  // swiftlint:disable function_body_length
  /// Moves every creation no call claimed within 24 hours to the Rubbish Bin,
  /// forgets its template so a late retry uploads the file again, and records
  /// one Notifications entry.
  func sweepStrays(mega: any MegaProtocol) async {
    let reader = ItemStoreReader(url: storeURL)
    guard let rubbish = try? reader.rubbishHandle() else {
      return
    }
    let now = clock.now
    let markers = (try? reader.unclaimedUploads()) ?? []
    for marker in markers
    where marker.isCreation
      && running[marker.identifier] == nil
      && marker.completedAt.addingTimeInterval(Self.strayLifetime) <= now
    {
      strayTasks[marker.identifier]?.cancel()
      strayTasks[marker.identifier] = nil
      do {
        let moved = try await mega.move(marker.node.handle, to: rubbish)
        guard
          let row = try ItemStoreWriter(url: storeURL).claimUnclaimedUpload(
            identifier: marker.identifier, node: moved, inTrash: true, now: now)
        else {
          continue
        }
        if let template = marker.templateIdentifier {
          try? ItemStoreWriter(url: storeURL).deleteCreatedItem(templateIdentifier: template)
        }
        try? FileManager.default.removeItem(
          at: stagingURL.appendingPathComponent(marker.identifier.hex))
        await notifications.record(
          KumoNotification(
            kind: .strayUpload,
            account: accountEmail,
            text:
              "Moved \(row.name) to the Rubbish Bin because no call picked it up within 24 hours.",
            date: now
          )
        )
        await callbacks.storeDidChange()
        logger?.info(
          "app moved a stray upload to the Rubbish Bin",
          .identifier(marker.identifier.hex),
          .identifier(moved.handle.hex)
        )
      } catch MegaError.nodeNotFound {
        // MEGA no longer has the node; drop the marker so it cannot block a retry.
        try? ItemStoreWriter(url: storeURL).deleteUnclaimedUpload(identifier: marker.identifier)
      } catch {
        logger?.error(
          "app failed to move a stray upload",
          .identifier(marker.identifier.hex),
          .error(error)
        )
      }
    }
    for marker in markers
    where marker.isCreation
      && marker.completedAt.addingTimeInterval(Self.strayLifetime) > now
    {
      scheduleStraySweep(item: marker.identifier, mega: mega)
    }
  }
  // swiftlint:enable function_body_length
}
