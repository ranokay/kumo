import Foundation
import Synchronization

/// The last 24 hours of finished and cancelled transfers, read by the Transfers
/// window. It lives for the run: only unresolved failed rows need to outlive a
/// restart (ADR-0012), and those are in the item store.
public final class TransferHistory: @unchecked Sendable {
  private let rows = Mutex<[TransferHistoryRow]>([])

  public init() {}

  public func record(_ row: TransferHistoryRow) {
    rows.withLock { $0.append(row) }
  }

  /// The rows the window keeps at `now`, newest first.
  public func recent(now: Date) -> [TransferHistoryRow] {
    let cutoff = now.addingTimeInterval(-TransfersModel.historyLifetime)
    return rows.withLock { rows in
      rows.filter { $0.date > cutoff }
        .sorted { lhs, rhs in
          if lhs.date != rhs.date { return lhs.date > rhs.date }
          return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
  }

  public var recorded: [TransferHistoryRow] {
    rows.withLock { $0 }
  }
}
