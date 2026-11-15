#if KUMO_DEBUG
  import Foundation
  import KumoLogic

  /// Kumo Dev's extra debug handlers, kept beside the app runtime's other
  /// handlers so the wire dispatch stays one line per command.
  extension AppRuntime {
    /// Debug builds read the switch from the app group; release builds pass
    /// `false` and follow the SDK's availability. The branch keeps `#available`
    /// in its condition so macOS 27 APIs stay guarded.
    func debugLogPlatformPath(variant: Variant) {
      let forceMacOS26 = DebugSwitches.read(from: variant.debugSwitchesURL).forceMacOS26
      if #available(macOS 27, *), !forceMacOS26 {
        logger.info("app uses the macOS 27 path", .flag(forceMacOS26))
      } else {
        logger.info("app uses the macOS 26 path", .flag(forceMacOS26))
      }
    }

    func handleTransfers(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      guard let transfers = await service.transfers(email: account) else {
        return .failure(id: id, reason: "no Account for \(account)")
      }
      return .transfers(id: id, transfers: Self.debugTransfers(transfers))
    }

    private static func debugTransfers(_ transfers: AccountTransfers) -> DebugTransfers {
      DebugTransfers(
        account: transfers.account,
        live: transfers.live.map { row in
          DebugTransfers.Live(
            account: row.account,
            item: row.item,
            name: row.name,
            direction: row.direction.rawValue,
            transferred: row.transferred,
            total: row.total,
            state: {
              switch row.state {
              case .uploading: return "uploading"
              case .downloading: return "downloading"
              case .streaming: return "streaming"
              case .waiting(let reason): return "waiting:\(reason)"
              }
            }(),
            reason: {
              if case .waiting(let reason) = row.state { return reason }
              return nil
            }(),
            keepsDownloaded: row.keepsDownloaded
          )
        },
        failed: transfers.failed.map { row in
          DebugTransfers.Failed(
            account: row.account,
            item: row.item,
            name: row.name,
            reason: row.reason,
            code: row.code.rawValue,
            date: row.date.timeIntervalSince1970
          )
        },
        history: transfers.history.map { row in
          DebugTransfers.History(
            account: row.account,
            item: row.item,
            name: row.name,
            direction: row.direction.rawValue,
            outcome: row.outcome.rawValue,
            date: row.date.timeIntervalSince1970
          )
        }
      )
    }

    func handleCancelTransfer(
      id: UUID,
      account: String,
      item: String,
      kind: String
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      guard await service.cancelTransfer(email: account, item: item, kind: kind) else {
        return .failure(id: id, reason: "no transfer for \(item)")
      }
      logger.info("debug cancelled a transfer", .identifier(item))
      return .transferCancelled(id: id)
    }

    func handleRetryFailedUploads(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      guard let count = await service.retryFailedUploads(email: account) else {
        return .failure(id: id, reason: "no Account for \(account)")
      }
      logger.info("debug retried a Drive's failed uploads", .count(count))
      return .uploadsRetried(id: id, count: count)
    }

    func handleRefuseUploads(
      id: UUID,
      account: String,
      code: String?
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      let parsed = code.flatMap(SocketUploadFailureCode.init(rawValue:))
      guard code == nil || parsed != nil else {
        return .failure(id: id, reason: "unknown upload failure code \(code ?? "-")")
      }
      guard await service.setRefusedUploads(email: account, code: parsed) else {
        return .failure(id: id, reason: "no Account for \(account)")
      }
      logger.info("debug set an Account's upload refusal", .identifier(code ?? "-"))
      return .uploadRefusalSet(id: id, code: code)
    }

    func handleSetDownloadSpeed(
      id: UUID,
      account: String,
      bytesPerSecond: Int64
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      guard
        let applied = await service.setDownloadSpeedLimit(
          email: account, bytesPerSecond: bytesPerSecond)
      else {
        return .failure(id: id, reason: "no Account for \(account)")
      }
      logger.info("debug set the download speed", .count(Int(bytesPerSecond)))
      return .downloadSpeedSet(id: id, applied: applied)
    }
  }
#endif
