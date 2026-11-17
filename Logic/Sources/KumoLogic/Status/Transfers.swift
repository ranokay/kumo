import Foundation

/// Which way one transfer moves.
public enum TransferDirection: String, Sendable, Equatable, Codable {
  case upload
  case download
  case stream
}

/// A live transfer's state, before the model merges the Account's failed calls.
public enum TransferRunState: Sendable, Equatable {
  case uploading
  case downloading
  case streaming
  /// The call failed in a way Kumo knows will clear, so the row says why and
  /// offers no Retry.
  case waiting(reason: String)
}

/// One transfer an Account is running now, as the engine reports it.
public struct LiveTransfer: Sendable, Equatable {
  public let account: String?
  public let item: String
  public let name: String
  public let direction: TransferDirection
  public let transferred: Int64
  public let total: Int64
  public let state: TransferRunState
  /// A kept download has no Cancel: Stop Keeping Downloaded or Pause hold it
  /// instead (ADR-0013).
  public let keepsDownloaded: Bool

  public init(
    account: String?,
    item: String,
    name: String,
    direction: TransferDirection,
    transferred: Int64,
    total: Int64,
    state: TransferRunState,
    keepsDownloaded: Bool = false
  ) {
    self.account = account
    self.item = item
    self.name = name
    self.direction = direction
    self.transferred = transferred
    self.total = total
    self.state = state
    self.keepsDownloaded = keepsDownloaded
  }
}

/// One call the Account failed and no later call cleared, read from the item
/// store.
public struct FailedTransferInput: Sendable, Equatable {
  public let account: String?
  public let item: String
  public let name: String
  public let reason: String
  public let code: SocketUploadFailureCode
  /// The user cancelled this upload. A cancelled Waiting row keeps the code
  /// the system holds so the Drive's Retry can signal it.
  public let cancelled: Bool
  public let date: Date

  public init(
    account: String?,
    item: String,
    name: String,
    reason: String,
    code: SocketUploadFailureCode,
    cancelled: Bool = false,
    date: Date
  ) {
    self.account = account
    self.item = item
    self.name = name
    self.reason = reason
    self.code = code
    self.cancelled = cancelled
    self.date = date
  }
}

/// How a transfer in the 24-hour history ended.
public enum TransferHistoryOutcome: String, Sendable, Equatable, Codable {
  case finished
  case cancelled
}

/// One finished or cancelled transfer, kept for the window's last 24 hours.
public struct TransferHistoryRow: Sendable, Equatable, Codable {
  public let account: String?
  public let item: String
  public let name: String
  public let direction: TransferDirection
  public let outcome: TransferHistoryOutcome
  public let date: Date

  public init(
    account: String?,
    item: String,
    name: String,
    direction: TransferDirection,
    outcome: TransferHistoryOutcome,
    date: Date
  ) {
    self.account = account
    self.item = item
    self.name = name
    self.direction = direction
    self.outcome = outcome
    self.date = date
  }
}

/// A live row after the model's rules: what the tab and the window draw.
public struct TransferRow: Sendable, Equatable, Identifiable {
  public enum State: Sendable, Equatable {
    case uploading
    case downloading
    case streaming
    case waiting(reason: String)
  }

  public let account: String?
  public let item: String
  public let name: String
  public let direction: TransferDirection
  public let state: State
  public let transferred: Int64
  public let total: Int64
  /// Every upload row except a Failed one has Cancel; a kept download does not.
  public let showsCancel: Bool

  public init(
    account: String?,
    item: String,
    name: String,
    direction: TransferDirection,
    state: State,
    transferred: Int64,
    total: Int64,
    showsCancel: Bool
  ) {
    self.account = account
    self.item = item
    self.name = name
    self.direction = direction
    self.state = state
    self.transferred = transferred
    self.total = total
    self.showsCancel = showsCancel
  }

  public var id: String {
    "\(account ?? "")|\(item)|\(direction.rawValue)"
  }

  public var reason: String? {
    if case .waiting(let reason) = state { return reason }
    return nil
  }
}

/// One Drive's Failed uploads and the one Retry that clears them.
public struct FailedTransferGroup: Sendable, Equatable, Identifiable {
  public let account: String?
  public let label: String
  public let rows: [TransferRow]
  /// Set when a row keeps a download; an upload row always has a reason.
  public let reason: String

  public init(account: String?, label: String, rows: [TransferRow], reason: String) {
    self.account = account
    self.label = label
    self.rows = rows
    self.reason = reason
  }

  public var id: String {
    account ?? ""
  }
}

/// Everything the Transfers surface needs, collected by the app.
public struct TransfersInput: Sendable, Equatable {
  public let live: [LiveTransfer]
  public let failed: [FailedTransferInput]
  public let history: [TransferHistoryRow]
  public let selected: PanelFilter
  public let now: Date

  public init(
    live: [LiveTransfer],
    failed: [FailedTransferInput],
    history: [TransferHistoryRow],
    selected: PanelFilter = .all,
    now: Date
  ) {
    self.live = live
    self.failed = failed
    self.history = history
    self.selected = selected
    self.now = now
  }
}

/// What one render of the Transfers tab and window shows.
public struct TransfersSnapshot: Sendable, Equatable {
  public let live: [TransferRow]
  public let failed: [FailedTransferGroup]
  public let history: [TransferHistoryRow]

  public init(
    live: [TransferRow],
    failed: [FailedTransferGroup],
    history: [TransferHistoryRow]
  ) {
    self.live = live
    self.failed = failed
    self.history = history
  }

  public var isEmpty: Bool {
    live.isEmpty && failed.isEmpty && history.isEmpty
  }
}

/// One Account's transfers, as its engine reports them to the app.
public struct AccountTransfers: Sendable, Equatable {
  public let account: String?
  public let live: [LiveTransfer]
  public let failed: [FailedTransferInput]
  public let history: [TransferHistoryRow]

  public init(
    account: String?,
    live: [LiveTransfer],
    failed: [FailedTransferInput],
    history: [TransferHistoryRow]
  ) {
    self.account = account
    self.live = live
    self.failed = failed
    self.history = history
  }
}

/// ADR-0012 and ADR-0013's Transfers rules. The views render this and hold no
/// rules of their own.
public enum TransfersModel {
  /// How long the window's history keeps a finished or cancelled row.
  public static let historyLifetime: TimeInterval = 24 * 60 * 60

  public static func snapshot(_ input: TransfersInput) -> TransfersSnapshot {
    let failed = filtered(input.failed, by: input.selected)
    let final = failed.filter { $0.code == .cannotSynchronize || $0.cancelled }
    let waiting = Dictionary(
      uniqueKeysWithValues:
        failed
        .filter { isWaiting($0.code) && !$0.cancelled }
        .map { ("\($0.account ?? "")|\($0.item)", $0) }
    )
    let failedItems = Set(final.map { "\($0.account ?? "")|\($0.item)" })

    let live = liveRows(
      filtered(input.live, by: input.selected),
      failedItems: failedItems,
      waiting: waiting
    )

    let groups = Dictionary(grouping: final, by: { $0.account })
      .map { account, rows -> FailedTransferGroup in
        let ordered = rows.sorted { lhs, rhs in
          if lhs.date != rhs.date { return lhs.date < rhs.date }
          return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return FailedTransferGroup(
          account: account,
          label: account ?? "Kumo",
          rows: ordered.map { failure in
            TransferRow(
              account: failure.account,
              item: failure.item,
              name: failure.name,
              direction: .upload,
              state: .waiting(reason: failure.reason),
              transferred: 0,
              total: 0,
              showsCancel: false
            )
          },
          reason: ordered.first?.reason ?? "Upload failed"
        )
      }
      .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }

    // A Waiting row does not need a live SDK transfer: an upload refused
    // before one starts (offline, signed out, full storage) is still a row
    // ADR-0012 shows, with its reason and Cancel.
    let liveKeys = Set(live.map { "\($0.account ?? "")|\($0.item)" })
    let waitingOnly = waiting.values
      .filter { !liveKeys.contains("\($0.account ?? "")|\($0.item)") }
      .map { failure in
        TransferRow(
          account: failure.account,
          item: failure.item,
          name: failure.name,
          direction: .upload,
          state: .waiting(reason: failure.reason),
          transferred: 0,
          total: 0,
          showsCancel: true
        )
      }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    let rows = (live + waitingOnly).sorted { lhs, rhs in
      if lhs.direction != rhs.direction { return rank(lhs.direction) < rank(rhs.direction) }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    let cutoff = input.now.addingTimeInterval(-historyLifetime)
    let history = input.history
      .filter { row in
        row.date > cutoff
          && (input.selected == .all
            || row.account == nil
            || row.account == input.selected.accountEmail)
      }
      .sorted { lhs, rhs in
        if lhs.date != rhs.date { return lhs.date > rhs.date }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
      }

    return TransfersSnapshot(live: rows, failed: groups, history: history)
  }

  /// The live rows after the final failures took their own group. Every other
  /// state keeps its row, Waiting included.
  private static func liveRows(
    _ rows: [LiveTransfer],
    failedItems: Set<String>,
    waiting: [String: FailedTransferInput]
  ) -> [TransferRow] {
    rows.filter { row in
      let key = "\(row.account ?? "")|\(row.item)"
      // A final upload failure is the Failed row, not a live one; a download
      // of the same item keeps its own row and controls. Every other upload
      // state keeps its live row, Waiting included.
      return row.direction != .upload || !failedItems.contains(key)
    }
    .map { row -> TransferRow in
      let key = "\(row.account ?? "")|\(row.item)"
      let state: TransferRow.State
      if row.direction == .upload, let failure = waiting[key] {
        state = .waiting(reason: failure.reason)
      } else {
        switch row.state {
        case .uploading: state = .uploading
        case .downloading: state = .downloading
        case .streaming: state = .streaming
        case .waiting(let reason): state = .waiting(reason: reason)
        }
      }
      return TransferRow(
        account: row.account,
        item: row.item,
        name: row.name,
        direction: row.direction,
        state: state,
        transferred: row.transferred,
        total: row.total,
        showsCancel: row.direction != .stream
          && !(row.direction == .download && row.keepsDownloaded)
      )
    }
    .sorted { lhs, rhs in
      if lhs.direction != rhs.direction { return rank(lhs.direction) < rank(rhs.direction) }
      return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }
  }

  /// Waiting covers the errors Kumo can name and later signal clear of
  /// (ADR-0012, ADR-0014). Everything else is not a Transfers row.
  static func isWaiting(_ code: SocketUploadFailureCode) -> Bool {
    switch code {
    case .serverUnreachable, .notAuthenticated, .insufficientQuota:
      return true
    case .cannotSynchronize, .directoryNotEmpty, .noSuchItem, .deletionRejected:
      return false
    }
  }

  private static func rank(_ direction: TransferDirection) -> Int {
    switch direction {
    case .upload: return 0
    case .download: return 1
    case .stream: return 2
    }
  }

  private static func filtered(_ live: [LiveTransfer], by filter: PanelFilter) -> [LiveTransfer] {
    guard case .account(let email) = filter else { return live }
    return live.filter { $0.account == nil || $0.account == email }
  }

  private static func filtered(
    _ failed: [FailedTransferInput],
    by filter: PanelFilter
  ) -> [FailedTransferInput] {
    guard case .account(let email) = filter else { return failed }
    return failed.filter { $0.account == nil || $0.account == email }
  }
}

extension PanelFilter {
  var accountEmail: String? {
    if case .account(let email) = self { return email }
    return nil
  }
}
