import Foundation
import KumoLogic

/// The Transfers surface's runtime side, kept out of the main class body so the
/// runtime's panel and window actions stay under their lint limits.
extension AppRuntime {
  /// The rows one filter shows: the panel tab uses the selected chip, the
  /// window its own Account picker.
  func transfersSnapshot(selected: PanelFilter) -> TransfersSnapshot {
    let transfers = Array(transfersByAccount.values)
    return TransfersModel.snapshot(
      TransfersInput(
        live: transfers.flatMap(\.live),
        failed: transfers.flatMap(\.failed),
        history: transfers.flatMap(\.history),
        selected: selected,
        now: Date()
      )
    )
  }

  func showTransfersWindow() {
    if transfersWindow == nil {
      transfersWindow = TransfersWindowController(runtime: self)
    }
    transfersWindow?.show()
  }

  func refreshTransfers() async {
    guard let service else { return }
    var refreshed: [String: AccountTransfers] = [:]
    for record in accounts {
      refreshed[record.domainIdentifier] = await service.transfers(email: record.email)
    }
    transfersByAccount = refreshed
  }

  /// The Transfers views call this while they are on screen; the count keeps
  /// one view closing from stopping the other's updates.
  func beginTransfersRefresh() {
    transfersRefreshUsers += 1
    guard transfersRefreshTask == nil else { return }
    transfersRefreshTask = Task { [weak self] in
      while !Task.isCancelled {
        await self?.refreshTransfers()
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  func endTransfersRefresh() {
    transfersRefreshUsers = max(0, transfersRefreshUsers - 1)
    guard transfersRefreshUsers == 0 else { return }
    transfersRefreshTask?.cancel()
    transfersRefreshTask = nil
  }

  func cancelTransfer(_ row: TransferRow) {
    guard let service, let email = row.account else { return }
    let logger = self.logger
    let kind = row.direction == .upload ? "upload" : "download"
    Task {
      let cancelled = await service.cancelTransfer(
        email: email, item: row.item, kind: kind)
      logger.info("app cancelled a transfer", .identifier(row.item), .flag(cancelled))
      await refreshTransfers()
    }
  }

  func retryFailedTransfers(account: String?) {
    guard let service, let email = account ?? accounts.first?.email else { return }
    let logger = self.logger
    Task {
      let count = await service.retryFailedUploads(email: email) ?? 0
      logger.info("app retried a Drive's failed uploads", .count(count))
      await refreshTransfers()
    }
  }

}
