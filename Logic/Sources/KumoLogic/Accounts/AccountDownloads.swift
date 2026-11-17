import Foundation

/// What a download hands back: a file holding the downloaded bytes and the
/// handle of the MEGA version those bytes belong to.
public struct DownloadedContents: Sendable, Equatable {
  public let path: URL
  public let handle: MegaHandle

  public init(path: URL, handle: MegaHandle) {
    self.path = path
    self.handle = handle
  }
}

public enum DownloadFailure: Error, Equatable, CustomStringConvertible {
  /// The call made no progress for its idle timeout (ADR-0013).
  case noProgress
  case cancelled
  /// The same socket call arrived twice; the stale one is released.
  case duplicateCall
  case notAFolder
  case itemMissing

  public var description: String {
    switch self {
    case .noProgress: return "the download made no progress"
    case .cancelled: return "cancelled"
    case .duplicateCall: return "the call was retried"
    case .notAFolder: return "the item is not a file"
    case .itemMissing: return "the item is not in the store"
    }
  }
}

/// Runs an Account's downloads and keeps the paths the File Provider handoff
/// uses. The engine owns one; nothing here touches the SDK's cache folder.
///
/// Staging lifecycle (ADR-0002, `NSFileProviderReplicatedExtension.h:344-356`):
/// a download writes `<staging>/<identifier>`. A call never receives that file:
/// it receives an APFS clone in `<staging>/Handoff/<fetch id>`, because the
/// system clones and unlinks what it is given and Kumo may still need the
/// source for a second fetch. A completed download with no call waiting keeps
/// its file so a `requestDownloadForItem` landing can answer from it; the next
/// fetch clones it and deletes it. A partial file is never offered as content.
actor AccountDownloads {
  private struct Waiter {
    let id: UUID
    let progress: @Sendable (MegaTransferProgress) -> Void
    var lastProgress: Date
    let continuation: CheckedContinuation<URL, any Error>
  }

  private struct Running {
    let token: MegaDownloadToken
    let handle: MegaHandle
    let path: URL
    let name: String
    var waiters: [UUID: Waiter]
    var lastTransferred: Int64
    var total: Int64
    /// A kept download has no Cancel: Stop Keeping Downloaded or Pause holds
    /// it instead (ADR-0013). Keep Downloaded is #84, so every download is
    /// user-opened for now and the intent still travels with the row.
    let keepsDownloaded: Bool
  }

  private struct Staged {
    let handle: MegaHandle
    let path: URL
  }

  private let domainIdentifier: String
  private let storeURL: URL
  private let stagingURL: URL
  private let fileProvider: any FileProviderManaging
  private let clock: any KumoClock
  private let pending: PendingWork
  private let idleTimeout: TimeInterval
  private let history: TransferHistory

  private var running: [ItemIdentifier: Running] = [:]
  private var staged: [ItemIdentifier: Staged] = [:]
  private var accountEmail: String?
  /// Calls cancelled before their fetch reached the engine. The extension
  /// sends fetch and cancel from separate queues, so the cancel can win; the
  /// fetch consumes this and answers cancelled.
  private var cancelledCalls: Set<UUID> = []

  init(
    domainIdentifier: String,
    storeURL: URL,
    stagingURL: URL,
    fileProvider: any FileProviderManaging,
    clock: any KumoClock,
    pending: PendingWork,
    idleTimeout: TimeInterval = 30,
    history: TransferHistory = TransferHistory()
  ) {
    self.domainIdentifier = domainIdentifier
    self.storeURL = storeURL
    self.stagingURL = stagingURL
    self.fileProvider = fileProvider
    self.clock = clock
    self.pending = pending
    self.idleTimeout = idleTimeout
    self.history = history
  }

  /// Downloads the file the row names, or attaches to a download already
  /// running for it. The returned file is a clone; the caller hands it to the
  /// extension and cannot delete the staged source behind it.
  func download(
    item: ItemIdentifier,
    call: UUID,
    row: StoredItem,
    mega: any MegaProtocol,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> DownloadedContents {
    guard row.kind == .file else { throw DownloadFailure.notAFolder }
    if cancelledCalls.remove(call) != nil {
      throw DownloadFailure.cancelled
    }

    if let kept = staged[item] {
      if kept.handle == row.handle, FileManager.default.fileExists(atPath: kept.path.path) {
        let handoff = try makeHandoff(from: kept.path, stagingURL: stagingURL)
        staged[item] = nil
        try? FileManager.default.removeItem(at: kept.path)
        return DownloadedContents(path: handoff, handle: kept.handle)
      }
      staged[item] = nil
      try? FileManager.default.removeItem(at: kept.path)
    }

    if running[item] == nil {
      start(item: item, row: row, mega: mega)
    }
    guard let running = running[item] else { throw DownloadFailure.itemMissing }
    let handle = running.handle

    let handoff: URL = try await withCheckedThrowingContinuation { continuation in
      // A transport retry can deliver the same call twice. Release the stale
      // waiter so its socket worker can finish; the newest request wins.
      if let stale = self.running[item]?.waiters.removeValue(forKey: call) {
        stale.continuation.resume(throwing: DownloadFailure.duplicateCall)
      }
      self.running[item]?.waiters[call] = Waiter(
        id: call,
        progress: progress,
        lastProgress: clock.now,
        continuation: continuation
      )
      Task { [weak self] in await self?.watch(item: item, waiter: call) }
    }
    return DownloadedContents(path: handoff, handle: handle)
  }

  /// Applies the landing rule to a download the SDK resumed by itself after a
  /// restart (ADR-0013). The file's name is the item identifier.
  func landResumed(path: URL, handle: MegaHandle) async {
    guard path.deletingLastPathComponent().standardizedFileURL == stagingURL.standardizedFileURL,
      let item = ItemIdentifier(hex: path.lastPathComponent)
    else {
      return
    }
    // A call in this run owns the transfer; its normal completion lands it.
    guard running[item] == nil else { return }
    staged[item] = Staged(handle: handle, path: path)
    await land(item: item, handle: handle, path: path)
  }

  /// Deletes what a crash can leave behind: every handoff clone (the system
  /// unlinks the ones it took) and every completed `<identifier>` file whose
  /// item left the store. The SDK writes an in-flight download to
  /// `.getxfer.<pid>.<n>.mega` beside the destination and renames it on
  /// completion (`src/localpath.cpp:619`), so those files are the partial bytes
  /// the transfer cache resumes from after a restart: the sweep leaves every
  /// `.getxfer.*.mega` alone.
  func sweepStaleFiles() {
    let manager = FileManager.default
    let handoff = stagingURL.appendingPathComponent("Handoff", isDirectory: true)
    if let files = try? manager.contentsOfDirectory(at: handoff, includingPropertiesForKeys: nil) {
      for file in files {
        try? manager.removeItem(at: file)
      }
    }
    guard
      let files = try? manager.contentsOfDirectory(
        at: stagingURL, includingPropertiesForKeys: nil)
    else {
      return
    }
    let reader = ItemStoreReader(url: storeURL)
    for file in files where file.lastPathComponent != "Handoff" {
      if isTransferTemporaryFile(file.lastPathComponent) { continue }
      let item = ItemIdentifier(hex: file.lastPathComponent)
      let row = item.flatMap { try? reader.item($0) } ?? nil
      if row == nil {
        try? manager.removeItem(at: file)
      }
    }
  }

  private func start(item: ItemIdentifier, row: StoredItem, mega: any MegaProtocol) {
    let destination = stagingURL.appendingPathComponent(item.hex)
    let token = MegaDownloadToken()
    running[item] = Running(
      token: token,
      handle: row.handle,
      path: destination,
      name: row.name,
      waiters: [:],
      lastTransferred: 0,
      total: row.size ?? 0,
      keepsDownloaded: false
    )
    Task { [weak self] in
      await self?.run(
        item: item,
        token: token,
        handle: row.handle,
        destination: destination,
        mega: mega
      )
    }
  }

  private func run(
    item: ItemIdentifier,
    token: MegaDownloadToken,
    handle: MegaHandle,
    destination: URL,
    mega: any MegaProtocol
  ) async {
    await pending.begin()
    do {
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try await mega.download(handle, as: token, to: destination) { [weak self] progress in
        Task { [weak self] in
          await self?.noteProgress(item: item, token: token, progress: progress)
        }
      }
      await finish(
        item: item, token: token, handle: handle, destination: destination, error: nil)
    } catch {
      await finish(
        item: item, token: token, handle: handle, destination: destination, error: error)
    }
    await pending.end()
  }

  private func finish(
    item: ItemIdentifier,
    token: MegaDownloadToken,
    handle: MegaHandle,
    destination: URL,
    error: (any Error)?
  ) async {
    // A run that a cancel or a newer fetch replaced must not touch the record
    // that holds the item now, nor the file it is writing.
    guard let finished = running[item], finished.token == token else { return }
    running[item] = nil
    if let error {
      for waiter in finished.waiters.values {
        waiter.continuation.resume(throwing: error)
      }
      return
    }
    if finished.waiters.isEmpty {
      guard FileManager.default.fileExists(atPath: destination.path) else { return }
      staged[item] = Staged(handle: handle, path: destination)
      await land(item: item, handle: handle, path: destination)
      recordFinished(finished, item: item)
      return
    }
    for waiter in finished.waiters.values {
      do {
        waiter.continuation.resume(
          returning: try makeHandoff(from: destination, stagingURL: stagingURL)
        )
      } catch {
        waiter.continuation.resume(throwing: error)
      }
    }
    try? FileManager.default.removeItem(at: destination)
    recordFinished(finished, item: item)
  }

  private func recordFinished(_ run: Running, item: ItemIdentifier) {
    history.record(
      TransferHistoryRow(
        account: accountEmail,
        item: item.hex,
        name: run.name,
        direction: .download,
        outcome: .finished,
        date: clock.now
      )
    )
  }

  /// Keeps a finished download only while the row still has its handle, then
  /// asks the system to fetch it so the file lands on disk (ADR-0013).
  private func land(item: ItemIdentifier, handle: MegaHandle, path: URL) async {
    let row = (try? ItemStoreReader(url: storeURL).item(item)) ?? nil
    guard let row, row.handle == handle else {
      staged[item] = nil
      try? FileManager.default.removeItem(at: path)
      return
    }
    await fileProvider.requestDownloadForItem(
      driveIdentifier: domainIdentifier,
      itemIdentifier: item.hex
    )
  }

  private func noteProgress(
    item: ItemIdentifier,
    token: MegaDownloadToken,
    progress: MegaTransferProgress
  ) {
    guard var running = running[item], running.token == token else { return }
    let now = clock.now
    running.lastTransferred = progress.transferred
    running.total = progress.total
    for id in running.waiters.keys {
      running.waiters[id]?.lastProgress = now
      running.waiters[id]?.progress(progress)
    }
    self.running[item] = running
  }

  private func watch(item: ItemIdentifier, waiter id: UUID) async {
    while true {
      guard let waiter = running[item]?.waiters[id] else { return }
      let remaining =
        waiter.lastProgress.addingTimeInterval(idleTimeout).timeIntervalSince(clock.now)
      if remaining <= 0 {
        timeOut(item: item, waiter: id)
        return
      }
      do {
        try await clock.sleep(for: remaining)
      } catch {
        return
      }
    }
  }

  private func timeOut(item: ItemIdentifier, waiter id: UUID) {
    guard var running = running[item], let waiter = running.waiters.removeValue(forKey: id) else {
      return
    }
    self.running[item] = running
    waiter.continuation.resume(throwing: DownloadFailure.noProgress)
  }

}

/// A per-call clone of a staged file, because the system clones and unlinks
/// what it is given and Kumo may still need the source for another fetch.
private func makeHandoff(from source: URL, stagingURL: URL) throws -> URL {
  let directory = stagingURL.appendingPathComponent("Handoff", isDirectory: true)
  let destination = directory.appendingPathComponent(UUID().uuidString.lowercased())
  try FileCloner.clone(from: source, to: destination)
  return destination
}

/// `LocalPath::tmpNameLocal()`: `.getxfer.<pid>.<n>.mega` in the destination's
/// folder (`src/localpath.cpp:619`). The SDK's transfer cache resumes from it.
private func isTransferTemporaryFile(_ name: String) -> Bool {
  name.hasPrefix(".getxfer.") && name.hasSuffix(".mega")
}

extension AccountDownloads {
  func setAccountEmail(_ email: String?) {
    accountEmail = email
  }

  /// Downloads the Transfers tab shows: the transfers a user opened, since a
  /// kept download has no Cancel (ADR-0013).
  func transfers() -> [LiveTransfer] {
    running.map { item, run in
      LiveTransfer(
        account: accountEmail,
        item: item.hex,
        name: run.name,
        direction: .download,
        transferred: run.lastTransferred,
        total: run.total,
        state: .downloading,
        keepsDownloaded: run.keepsDownloaded
      )
    }
    .sorted { $0.item < $1.item }
  }

  /// Cancel from the Transfers window: stops the SDK download, throws away the
  /// bytes, fails every call waiting on it with `cancelled`, and puts a
  /// Cancelled row in the history (ADR-0013).
  @discardableResult
  func cancel(item: ItemIdentifier, mega: any MegaProtocol) async -> Bool {
    guard let running = running[item] else { return false }
    self.running[item] = nil
    for waiter in running.waiters.values {
      waiter.continuation.resume(throwing: DownloadFailure.cancelled)
    }
    await mega.cancelDownload(running.handle, as: running.token)
    if self.running[item] == nil {
      try? FileManager.default.removeItem(at: running.path)
    }
    history.record(
      TransferHistoryRow(
        account: accountEmail,
        item: item.hex,
        name: running.name,
        direction: .download,
        outcome: .cancelled,
        date: clock.now
      )
    )
    return true
  }

  /// Fails the call `call` and, once no other call waits on the run, stops the
  /// SDK download and deletes its bytes. A delayed cancel from an earlier call
  /// finds no waiter here and leaves a newer call's run alone.
  func cancel(item: ItemIdentifier, call: UUID, mega: any MegaProtocol) async {
    if var running = running[item] {
      guard let waiter = running.waiters.removeValue(forKey: call) else {
        // The fetch for this call has not reached the engine yet.
        cancelledCalls.insert(call)
        return
      }
      if running.waiters.isEmpty {
        self.running[item] = nil
        await mega.cancelDownload(running.handle, as: running.token)
        // A fetch that arrived while the cancel was in flight may have started
        // a new run at the same path; only delete it when the item is idle.
        if self.running[item] == nil {
          try? FileManager.default.removeItem(at: running.path)
        }
      } else {
        self.running[item] = running
      }
      waiter.continuation.resume(throwing: DownloadFailure.cancelled)
      return
    }
    // No run yet: the fetch may still be on its way, so remember the call. A
    // completed file waiting for `requestDownloadForItem` is left in place.
    cancelledCalls.insert(call)
  }
}
