import Foundation

/// Rebuilds an Account's item store from the SDK after it was lost (ADR-0003,
/// ADR-0004, CONF-12).
///
/// The store is named after the domain identifier, so a lost store is a lost
/// file. The rebuild writes the SDK's whole tree into a fresh store, which mints
/// new identifiers for every item and a new epoch for the journal. The system
/// still holds the old identifiers, so the app asks it to re-import the items on
/// disk (`reimportItems(below: .rootContainer)`); each `createItem` with
/// `.mayAlreadyExist` then hands the item its new identifier.
///
/// Between the two the store cannot answer for the identifiers the system holds,
/// so the rebuild marker keeps the extension answering retryably. `noSuchItem`
/// would make the system drop the file on disk, and `syncAnchorExpired` would
/// make it rescan items that are not in the store yet.
extension AccountEngine {
  /// What a rebuild wrote.
  public struct RebuildReport: Sendable, Equatable {
    public let itemCount: Int
    public let epoch: UInt64

    public init(itemCount: Int, epoch: UInt64) {
      self.itemCount = itemCount
      self.epoch = epoch
    }
  }

  /// The wait before the first retry of a `reimportItems` the system refused,
  /// doubling to the cap. The marker stays up until one attempt succeeds, so the
  /// Drive answers retryably rather than losing what is on disk.
  static let reimportRetryFirst: TimeInterval = 1
  static let reimportRetryMaximum: TimeInterval = 60

  /// Deletes the Account's item store and writes a new one from the SDK's tree,
  /// then begins the system's re-import of the items on disk.
  ///
  /// It throws when the tree cannot be read (the old store is kept and the
  /// marker is cleared) or when the system refuses the re-import (the new store
  /// is kept, the marker stays, and the retries are already armed).
  @discardableResult
  public func rebuildItemStore() async throws -> RebuildReport {
    guard let mega, record != nil else { throw MegaError.notSignedIn }
    await pending.begin()
    do {
      let report = try await writeRebuiltStore(mega: mega)
      await pending.end()
      return report
    } catch {
      await pending.end()
      throw error
    }
  }

  /// Finishes a rebuild an earlier run left half done: it wrote the store but
  /// stopped before the system took the re-import, so the marker is still up and
  /// the Drive answers retryably. Resume calls the same re-import here, and a
  /// refusal arms the retries (ADR-0003, CONF-12).
  func finishPendingRebuild() async {
    let marker = RebuildMarker(storeURL: storeURL(for: domainIdentifier))
    guard marker.isSet else { return }
    do {
      try await beginReimport(marker: marker)
      logger?.info("app finished a pending re-import on resume")
    } catch {
      logger?.error(
        "app could not finish a pending re-import on resume",
        .error(error)
      )
    }
  }

  /// The rebuild a resume runs when the store file is gone. A failed re-import
  /// does not fail the resume: the store is written, the marker keeps the Drive
  /// answering retryably, and the retry that is already armed finishes the job.
  func rebuildLostStore(mega: any MegaProtocol) async throws {
    do {
      let report = try await writeRebuiltStore(mega: mega)
      logger?.info("app rebuilt a lost item store", .count(report.itemCount))
    } catch {
      guard (try? ItemStoreReader(url: storeURL(for: domainIdentifier)).anchor()) != nil else {
        throw error
      }
      logger?.error(
        "app rebuilt a lost item store but the system did not take the re-import",
        .error(error)
      )
    }
  }

  /// The rebuild itself. The tree is read before anything is deleted, so a
  /// failed read leaves the Account exactly as it was.
  private func writeRebuiltStore(mega: any MegaProtocol) async throws -> RebuildReport {
    let marker = RebuildMarker(storeURL: storeURL(for: domainIdentifier))
    // A rebuild that never reached the re-import leaves its marker behind, and
    // that marker describes the store this rebuild is about to replace.
    let markerWasSet = marker.isSet
    // A marker that cannot be written aborts here, with nothing deleted: without
    // it the extension would answer `noSuchItem` for identifiers the old store
    // issued (ADR-0003, CONF-12).
    try marker.set()
    // The feed is held before the tree is read: a batch that arrives while the
    // snapshot is taken must not be applied to the store this rebuild replaces,
    // or it would be in neither the snapshot nor the new store (ADR-0004).
    changeApplier?.hold()
    let root: MegaNode
    let rubbish: MegaNode
    let nodes: [MegaNode]
    let stagingFolder: MegaHandle
    do {
      root = try await mega.rootNode()
      rubbish = try await mega.rubbishNode()
      nodes = try await accountNodes(mega, root: root.handle, rubbish: rubbish.handle)
      stagingFolder = try await staging.findOrCreate(mega: mega, root: root.handle)
    } catch {
      // Nothing was deleted, so the old store still answers: the marker never
      // belonged to it, and the batches held during the read apply to it.
      if !markerWasSet {
        marker.clear()
      }
      changeApplier?.goLive()
      throw error
    }

    await uploads.forgetStore()
    discardStore(for: domainIdentifier)
    let storeURL = storeURL(for: domainIdentifier)
    let writer = try ItemStoreWriter(url: storeURL)
    try writer.writeFullDrive(
      root: root.handle,
      trashRoot: rubbish.handle,
      items: nodes,
      staging: stagingFolder,
      rebuilt: true
    )
    try writer.setStagingHandle(stagingFolder)
    let reader = ItemStoreReader(url: storeURL)
    let anchor = try reader.anchor()
    let itemCount = try reader.itemCount()
    // The tree was just read, so nothing is owed to a reconciliation a failed
    // write or an abandoned reload marked on the old store.
    reconcileMarker.clear()
    logger?.info(
      "app rebuilt the item store",
      .count(itemCount),
      .identifier(String(format: "%016llx", anchor.epoch))
    )
    // Batches that arrived during the write apply to the new store now.
    changeApplier?.goLive()
    try await beginReimport(marker: marker)
    return RebuildReport(itemCount: itemCount, epoch: anchor.epoch)
  }

  /// Asks the system to re-import the items on disk. A refusal leaves the marker
  /// up and arms the retries, so no read can answer for an old identifier
  /// meanwhile.
  private func beginReimport(marker: RebuildMarker) async throws {
    do {
      try await fileProvider.reimportItems(driveIdentifier: domainIdentifier)
    } catch {
      logger?.error("app could not begin the system's re-import", .error(error))
      startReimportRetries(marker: marker)
      throw error
    }
    marker.clear()
    logger?.info("app began the system's re-import")
    // The system rebuilt its backing store, so the working set is enumerated
    // from the start: every item that is not on disk comes back from the store.
    await storeDidChange()
  }

  /// Retries the re-import until the system takes it, with the marker up.
  private func startReimportRetries(marker: RebuildMarker) {
    guard reimportRetryTask == nil else { return }
    reimportRetryTask = Task { [weak self] in
      var delay = Self.reimportRetryFirst
      while !Task.isCancelled {
        guard let self else { return }
        do {
          try await self.clock.sleep(for: delay)
        } catch {
          return
        }
        do {
          try await self.fileProvider.reimportItems(driveIdentifier: self.domainIdentifier)
        } catch {
          self.logger?.error("app could not begin the system's re-import", .error(error))
          delay = min(delay * 2, Self.reimportRetryMaximum)
          continue
        }
        await self.finishedReimportRetry(marker: marker)
        return
      }
    }
  }

  /// Ends the retries once the system took the re-import.
  private func finishedReimportRetry(marker: RebuildMarker) async {
    reimportRetryTask = nil
    marker.clear()
    logger?.info("app began the system's re-import")
    await storeDidChange()
  }

  /// Ends a retry a shutdown or a later rebuild replaced.
  func cancelReimportRetries() {
    reimportRetryTask?.cancel()
    reimportRetryTask = nil
  }
}
