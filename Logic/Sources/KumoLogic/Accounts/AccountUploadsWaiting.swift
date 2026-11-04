import Foundation

/// The calls waiting on a run, and the progress their sinks receive.
extension AccountUploads {
  /// Waits for this item's upload, if one is running. `deleteItem` uses it so
  /// the Rubbish Bin holds the last save (ADR-0012).
  func awaitRunning(_ item: ItemIdentifier) async {
    while let run = running[item] {
      _ = await run.task.value
    }
  }

  func wait(
    item: ItemIdentifier,
    call: UUID,
    kind: MegaNodeKind,
    progress: @escaping @Sendable (MegaTransferProgress) -> Void
  ) async throws -> StoredItem {
    while true {
      guard var run = running[item] else {
        removeSink(item: item, call: call)
        if let row = completed[item] { return row }
        throw UploadFailure.itemMissing
      }
      if run.sinks[call] == nil {
        run.sinks[call] = progress
        running[item] = run
      }
      let task = run.task
      do {
        if kind == .folder {
          // A content-less change has ten seconds before its call fails. The
          // request and its claim carry on, and the system's retry attaches.
          try await CompletionRace.wait(timeout: Self.contentlessTimeout, clock: clock) {
            _ = try await task.value.get()
          }
        }
        let result = await task.value
        removeSink(item: item, call: call)
        switch result {
        case .success(let row):
          return row
        case .failure(UploadFailure.superseded):
          continue
        case .failure(let error):
          throw error
        }
      } catch CompletionRace.Failure.timedOut {
        removeSink(item: item, call: call)
        logger?.warning(
          "app upload call timed out",
          .identifier(item.hex)
        )
        throw UploadFailure.serverUnreachable
      } catch {
        removeSink(item: item, call: call)
        throw error
      }
    }
  }

  func noteProgress(
    item: ItemIdentifier,
    run id: UUID,
    value: MegaTransferProgress
  ) {
    guard let run = running[item], run.id == id else { return }
    for sink in run.sinks.values {
      sink(value)
    }
  }

  func removeSink(item: ItemIdentifier, call: UUID) {
    guard var run = running[item] else { return }
    run.sinks.removeValue(forKey: call)
    running[item] = run
  }
}
