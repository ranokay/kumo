import Foundation
import Synchronization
import Testing

@testable import KumoLogic

/// The applier tests never reconcile a reload.
private func ignoreReload() {
  // Nothing to reconcile.
}

/// A write failure keeps the batch at the head of the applier's queue, so a
/// later batch retries it before applying itself and the journal stays ordered.
@Suite("Store change applier")
struct StoreChangeApplierTests {
  @Test func aFailedBatchIsRetriedBeforeNewerBatches() throws {
    let directory = try makeTemporaryDirectory("applier-retry")
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appendingPathComponent("store.sqlite")
    // A directory at the store path makes the first writer open fail.
    try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)

    let writes = Mutex(0)
    let applier = StoreChangeApplier(
      storeURL: storeURL,
      clock: SystemKumoClock(),
      logger: nil,
      holding: false,
      onWrite: {
        writes.withLock { $0 += 1 }
      },
      onReload: ignoreReload
    )

    let root = MegaHandle(0xA100)
    let folder = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let file = node(0xC100, parent: folder.handle, name: "budget.csv", kind: .file, size: 3)
    let renamed = node(
      0xC100, parent: folder.handle, name: "renamed.csv", kind: .file, size: 3)

    applier.receive(
      .changes(MegaNodeChangeBatch(changes: [MegaNodeChange(node: file, isRemoved: false)])))
    #expect(writes.withLock { $0 } == 0, "a failed open wrote a change")

    try FileManager.default.removeItem(at: storeURL)
    let writer = try ItemStoreWriter(url: storeURL)
    try writer.writeFullDrive(root: root, items: [folder])

    applier.receive(
      .changes(MegaNodeChangeBatch(changes: [MegaNodeChange(node: renamed, isRemoved: false)])))

    let reader = ItemStoreReader(url: storeURL)
    #expect(try reader.item(at: ["Documents", "renamed.csv"])?.handle == file.handle)
    #expect(writes.withLock { $0 } == 2, "the retried and newer batches did not both apply")
  }

  @Test func aFailedBatchRetriesOnTheClock() async throws {
    let directory = try makeTemporaryDirectory("applier-clock")
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appendingPathComponent("store.sqlite")
    try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
    let clock = ManualKumoClock()
    let writes = Mutex(0)
    let applier = StoreChangeApplier(
      storeURL: storeURL,
      clock: clock,
      logger: nil,
      holding: false,
      onWrite: {
        writes.withLock { $0 += 1 }
      },
      onReload: ignoreReload
    )

    let root = MegaHandle(0xA100)
    let folder = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let file = node(0xC100, parent: folder.handle, name: "budget.csv", kind: .file, size: 3)
    applier.receive(
      .changes(MegaNodeChangeBatch(changes: [MegaNodeChange(node: file, isRemoved: false)])))
    #expect(writes.withLock { $0 } == 0)

    try FileManager.default.removeItem(at: storeURL)
    let writer = try ItemStoreWriter(url: storeURL)
    try writer.writeFullDrive(root: root, items: [folder])

    let sleeperDeadline = Date().addingTimeInterval(2)
    while clock.sleeperCount == 0, Date() < sleeperDeadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(clock.sleeperCount == 1, "the failure did not schedule a retry")
    clock.advance(by: 1)

    let deadline = Date().addingTimeInterval(2)
    while writes.withLock({ $0 }) == 0, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(writes.withLock { $0 } == 1)
    #expect(try ItemStoreReader(url: storeURL).item(at: ["Documents", "budget.csv"]) != nil)
  }

  @Test("a failed batch records that the store owes a reconciliation")
  func aFailedBatchRecordsTheDebt() throws {
    let directory = try makeTemporaryDirectory("applier-debt")
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appendingPathComponent("store.sqlite")
    try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
    let applier = StoreChangeApplier(
      storeURL: storeURL,
      clock: ManualKumoClock(),
      logger: nil,
      holding: false,
      onWrite: {
        // The write never succeeds in this test.
      },
      onReload: ignoreReload
    )
    let marker = ReconcileMarker(storeURL: storeURL)
    #expect(!marker.isSet)

    let file = node(0xC100, parent: MegaHandle(0xB100), name: "budget.csv", kind: .file, size: 3)
    applier.receive(
      .changes(MegaNodeChangeBatch(changes: [MegaNodeChange(node: file, isRemoved: false)])))

    #expect(marker.isSet, "a batch MEGA has moved past left no record when its write failed")
  }

  @Test("a batch that keeps failing is retried past the fast attempts, once a minute")
  func aPersistentFailureKeepsRetrying() async throws {
    let directory = try makeTemporaryDirectory("applier-persistent")
    defer { try? FileManager.default.removeItem(at: directory) }
    let storeURL = directory.appendingPathComponent("store.sqlite")
    try FileManager.default.createDirectory(at: storeURL, withIntermediateDirectories: true)
    let clock = ManualKumoClock()
    let writes = Mutex(0)
    let applier = StoreChangeApplier(
      storeURL: storeURL,
      clock: clock,
      logger: nil,
      holding: false,
      onWrite: {
        writes.withLock { $0 += 1 }
      },
      onReload: ignoreReload
    )
    let root = MegaHandle(0xA100)
    let folder = node(0xB100, parent: root, name: "Documents", kind: .folder)
    let file = node(0xC100, parent: folder.handle, name: "budget.csv", kind: .file, size: 3)
    applier.receive(
      .changes(MegaNodeChangeBatch(changes: [MegaNodeChange(node: file, isRemoved: false)])))

    // Five fast retries, a second apart, all fail.
    for _ in 0..<5 {
      try await waitForSleeper(clock)
      clock.advance(by: 1)
    }
    // The sixth is scheduled a minute out, with no further batch to trigger it.
    try await waitForSleeper(clock)
    try FileManager.default.removeItem(at: storeURL)
    try ItemStoreWriter(url: storeURL).writeFullDrive(root: root, items: [folder])
    clock.advance(by: 59)
    try await Task.sleep(for: .milliseconds(50))
    #expect(writes.withLock { $0 } == 0, "the slow retry ran before its minute")
    clock.advance(by: 1)

    let deadline = Date().addingTimeInterval(2)
    while writes.withLock({ $0 }) == 0, Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(writes.withLock { $0 } == 1, "the batch was never applied once writes worked")
    #expect(try ItemStoreReader(url: storeURL).item(at: ["Documents", "budget.csv"]) != nil)
  }

  private func waitForSleeper(_ clock: ManualKumoClock) async throws {
    let deadline = Date().addingTimeInterval(2)
    while clock.sleeperCount == 0, Date() < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(clock.sleeperCount == 1, "the failure did not schedule a retry")
  }

  private func node(
    _ handle: UInt64,
    parent: MegaHandle?,
    name: String,
    kind: MegaNodeKind,
    size: Int64? = nil
  ) -> MegaNode {
    MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .file ? size : nil,
      creationDate: Date(timeIntervalSince1970: 1_800_000_000),
      modificationDate: Date(timeIntervalSince1970: 1_800_000_000),
      fingerprint: nil
    )
  }
}
