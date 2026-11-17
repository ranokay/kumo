#if KUMO_DEBUG
  import AppKit
  import Foundation
  import KumoLogic

  /// Kumo Dev's debug socket. It sits beside `kumo.sock` in the app group and
  /// answers the live runner's typed commands. The handler may wait for minutes,
  /// so the socket queue blocks on one request at a time.
  final class DebugSocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (DebugRequest) async -> DebugAnswer

    private let server: UnixSocketServer<DebugMessage>
    private let logger: KumoLogger

    init(
      path: URL,
      authorizer: DebugAuthorizer,
      logger: KumoLogger,
      handler: @escaping Handler
    ) throws {
      self.logger = logger
      self.server = try UnixSocketServer<DebugMessage>(path: path, timeout: 30) {
        [logger, authorizer] message, _ in
        guard case .request(let envelope) = message else { return [] }
        let request = envelope.request
        guard authorizer.isAuthorized(envelope) else {
          logger.error("debug socket rejected a command", .identifier(request.commandName))
          return [.answer(.failure(id: request.requestID, reason: "unauthorized"))]
        }
        logger.info(
          "debug socket received a command",
          .identifier(request.commandName),
          .identifier(request.requestID.uuidString)
        )

        let box = ReplyBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task {
          box.store(.answer(await handler(request)))
          semaphore.signal()
        }
        semaphore.wait()

        guard let reply = box.message else { return [] }
        logger.info(
          "debug socket answered a command",
          .identifier(request.commandName),
          .identifier(request.requestID.uuidString)
        )
        return [reply]
      }
      server.start()
    }
  }

  nonisolated private final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DebugMessage?

    var message: DebugMessage? {
      lock.lock()
      defer { lock.unlock() }
      return stored
    }

    func store(_ message: DebugMessage) {
      lock.lock()
      stored = message
      lock.unlock()
    }
  }

  extension AppRuntime {
    // The wire dispatch is one case per command, as the protocol enumerates
    // them; the handlers themselves stay in the debug extension files.
    @MainActor
    // swiftlint:disable:next function_body_length
    func handleDebug(
      _ request: DebugRequest
    ) async -> DebugAnswer {
      switch request {
      case .signIn(let id, let email, let password):
        return await handleSignIn(id: id, email: email, password: password)
      case .driveStates(let id):
        return await handleDriveStates(id: id)
      case .waitUntilStable(let id, let account, let timeout):
        return await handleWait(id: id, account: account, timeout: timeout)
      case .readRow(let id, let account, let path):
        return await handleReadRow(id: id, account: account, path: path)
      case .evictItem(let id, let account, let path):
        return await handleEvictItem(id: id, account: account, path: path)
      case .evictIdentifier(let id, let account, let identifier):
        return await handleEvictIdentifier(
          id: id, account: account, identifier: identifier)
      case .holdWorkingSetSignal(let id, let account):
        return await handleWorkingSetSignal(id: id, account: account, hold: true)
      case .releaseWorkingSetSignal(let id, let account):
        return await handleWorkingSetSignal(id: id, account: account, hold: false)
      case .forceCatchUp(let id, let account):
        return await handleForceCatchUp(id: id, account: account)
      case .forceReload(let id, let account):
        return await handleForceReload(id: id, account: account)
      case .placeItem(let id, let account, let path, let source, let kind):
        return await handlePlaceItem(
          id: id, account: account, path: path, source: source, kind: kind)
      case .changeItem(let id, let account, let operation, let path, let destination):
        return await handleChangeItem(
          id: id,
          account: account,
          operation: operation,
          path: path,
          destination: destination
        )
      case .armEdit(let id, let account, let path, let name, let parentPath):
        return await handleArmEdit(
          id: id, account: account, path: path, name: name, parentPath: parentPath)
      case .armStopPoint(let id, let account, let point):
        return await handleStopPoint(id: id, account: account, point: point, arm: true)
      case .waitForStopPoint(let id, let account, let point, let timeout):
        return await handleWaitForStopPoint(
          id: id, account: account, point: point, timeout: timeout)
      case .releaseStopPoint(let id, let account, let point):
        return await handleStopPoint(id: id, account: account, point: point, arm: false)
      case .readLocalName(let id, let account, let identifier):
        return await handleReadLocalName(
          id: id, account: account, identifier: identifier)
      case .uploadStates(let id, let account):
        return await handleUploadStates(id: id, account: account)
      case .setUploadSpeed(let id, let account, let bytesPerSecond):
        return await handleSetUploadSpeed(
          id: id, account: account, bytesPerSecond: bytesPerSecond)
      case .setDownloadSpeed(let id, let account, let bytesPerSecond):
        return await handleSetDownloadSpeed(
          id: id, account: account, bytesPerSecond: bytesPerSecond)
      case .setNotificationSwitches(let id, let conflictsAndErrors, let finishedUploads):
        notifyConflictsAndErrors = conflictsAndErrors
        notifyFinishedUploads = finishedUploads
        logger.info(
          "debug set the notification switches",
          .flag(conflictsAndErrors),
          .flag(finishedUploads)
        )
        return .notificationSwitchesSet(id: id)
      case .deliveredNotifications(let id):
        return await handleDeliveredNotifications(id: id)
      case .deleteItemStore(let id, let account):
        return await handleDeleteItemStore(id: id, account: account)
      case .setOffline(let id, let account, let offline):
        return await handleSetOffline(id: id, account: account, offline: offline)
      case .transfers(let id, let account):
        return await handleTransfers(id: id, account: account)
      case .cancelTransfer(let id, let account, let item, let kind):
        return await handleCancelTransfer(
          id: id, account: account, item: item, kind: kind)
      case .retryFailedUploads(let id, let account):
        return await handleRetryFailedUploads(id: id, account: account)
      case .refuseUploads(let id, let account, let code):
        return await handleRefuseUploads(id: id, account: account, code: code)
      case .showTransfersWindow(let id):
        DispatchQueue.main.async { [weak self] in
          self?.showTransfersWindow()
        }
        return .transfersWindowShown(id: id)
      case .showSignInWindow(let id, let step):
        guard let signInStep = DebugSignInStep(rawValue: step) else {
          return .failure(id: id, reason: "unknown sign-in step \(step)")
        }
        DispatchQueue.main.async { [weak self] in
          self?.previewSignInWindow(step: signInStep)
        }
        return .signInWindowShown(id: id)
      case .showQuitPrompt(let id):
        DispatchQueue.main.async { [weak self] in
          self?.confirmQuit()
        }
        return .quitPromptShown(id: id)
      case .quit(let id):
        // The same call the dialog's Quit button makes. The app answers the
        // termination once every engine has committed its SDK transfer cache.
        DispatchQueue.main.async {
          NSApplication.shared.terminate(nil)
        }
        return .quitting(id: id)
      }
    }

    private func handleDeliveredNotifications(id: UUID) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      let delivered = await service.deliveredNotifications()
      return .deliveredNotifications(
        id: id,
        notifications: delivered.notifications,
        authorization: delivered.authorization
      )
    }

    private func handleDeleteItemStore(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        let report = try await service.deleteItemStore(email: account)
        logger.info(
          "debug rebuilt an Account's item store",
          .count(report.itemCount),
          .identifier(String(format: "%016llx", report.epoch))
        )
        return .itemStoreDeleted(
          id: id,
          itemCount: report.itemCount,
          epoch: String(format: "%016llx", report.epoch)
        )
      } catch {
        logger.error("debug rebuild of an item store failed", .error(error))
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleSetOffline(
      id: UUID,
      account: String,
      offline: Bool
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      await service.setOffline(email: account, offline: offline)
      logger.info("debug set an Account's offline state", .flag(offline))
      return .offlineSet(id: id, offline: offline)
    }

    private func handleUploadStates(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      let states = await service.uploadStates(email: account)
      return .uploads(
        id: id,
        uploads: states.map {
          DebugUpload(
            item: $0.item,
            name: $0.name,
            transferred: $0.transferred,
            total: $0.total,
            resumedFrom: $0.resumedFrom,
            running: $0.running
          )
        }
      )
    }

    private func handleSetUploadSpeed(
      id: UUID,
      account: String,
      bytesPerSecond: Int64
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      guard
        let applied = await service.setUploadSpeedLimit(
          email: account, bytesPerSecond: bytesPerSecond)
      else {
        return .failure(id: id, reason: "no Account for \(account)")
      }
      logger.info("debug set the upload speed", .count(Int(bytesPerSecond)))
      return .uploadSpeedSet(id: id, applied: applied)
    }

    private func handleChangeItem(
      id: UUID,
      account: String,
      operation: String,
      path: String,
      destination: String?
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.changeItem(
          email: account,
          operation: operation,
          path: path,
          destination: destination
        )
        logger.info("debug changed an item", .answer(operation), .path(path))
        return .itemChanged(id: id)
      } catch {
        logger.error("debug change item failed", .answer(operation), .error(error))
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleArmEdit(
      id: UUID,
      account: String,
      path: String,
      name: String?,
      parentPath: String?
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.armEdit(
          email: account, path: path, name: name, parentPath: parentPath)
        logger.info("debug armed an edit", .path(path))
        return .editArmed(id: id)
      } catch {
        logger.error("debug arm edit failed", .path(path), .error(error))
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handlePlaceItem(
      id: UUID,
      account: String,
      path: String,
      source: String?,
      kind: String
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.placeItem(
          email: account, path: path, source: source, kind: kind)
        logger.info("debug placed an item", .path(path), .answer(kind))
        return .itemPlaced(id: id)
      } catch {
        // The system error names the item's full path, which holds the
        // Account's email; the answer still carries the reason.
        logger.error(
          "debug place item failed",
          .path(path)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    func serviceFailure(id: UUID) -> DebugAnswer {
      .failure(id: id, reason: "Kumo could not reach its app group")
    }

    private func handleSignIn(id: UUID, email: String, password: String) async -> DebugAnswer {
      await startupTask?.value
      guard let service else { return serviceFailure(id: id) }
      do {
        let result = try await service.debugSignIn(email: email, password: password)
        accounts = service.accounts()
        status = "Signed in as \(result.record.email)"
        signInWindow?.close()
        signInWindow = nil
        if await service.hasSignedInEngine() {
          appNap.begin()
        }
        logger.info(
          "debug sign-in succeeded",
          .identifier(result.path.rawValue),
          .identifier(result.record.domainIdentifier)
        )
        return .signedIn(id: id, email: result.record.email, path: result.path)
      } catch {
        logger.error(
          "debug sign-in failed",
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleDriveStates(id: UUID) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        let states = try await service.domainStates()
        return .driveStates(
          id: id,
          drives: states.map {
            DebugDriveState(
              identifier: $0.identifier,
              displayName: $0.displayName,
              userEnabled: $0.userEnabled,
              finderPath: $0.finderPath
            )
          }
        )
      } catch {
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleWait(id: UUID, account: String, timeout: TimeInterval) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        let report = try await service.waitUntilStable(email: account, timeout: timeout)
        logger.info(
          "debug wait until stable",
          .elapsedMilliseconds(Int(report.elapsed * 1000))
        )
        return .stable(id: id, elapsed: report.elapsed)
      } catch {
        logger.error(
          "debug wait until stable failed",
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleReadRow(id: UUID, account: String, path: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        if let row = try await service.readRow(email: account, path: path) {
          return .row(id: id, row: DebugRow(row))
        }
        if ItemIdentifier(hex: path) != nil,
          let row = try await service.readRow(email: account, identifier: path)
        {
          return .row(id: id, row: DebugRow(row))
        }
        return .failure(id: id, reason: "no item-store row at \(path)")
      } catch {
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleWorkingSetSignal(
      id: UUID,
      account: String,
      hold: Bool
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.setWorkingSetSignalHeld(email: account, held: hold)
        return hold ? .signalHeld(id: id) : .signalReleased(id: id)
      } catch {
        logger.error(
          "debug working-set hold failed",
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleEvictIdentifier(
      id: UUID,
      account: String,
      identifier: String
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.evictItem(email: account, identifier: identifier)
        return .evicted(id: id)
      } catch {
        // The system error names the item's full path, which holds the
        // Account's email; the answer still carries the reason.
        logger.error(
          "debug evict by identifier failed",
          .identifier(identifier)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleEvictItem(id: UUID, account: String, path: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.evictItem(email: account, path: path)
        return .evicted(id: id)
      } catch {
        logger.error(
          "debug evict failed",
          .path(path),
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    /// Runs the same per-Account catch-up path a wake or network event uses,
    /// timeout included.
    private func handleForceCatchUp(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.catchUp(email: account)
        logger.info("debug catch-up completed")
        return .caughtUp(id: id)
      } catch {
        logger.error(
          "debug catch-up failed",
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }

    private func handleForceReload(id: UUID, account: String) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        try await service.reload(email: account)
        logger.info("debug reload completed")
        return .reloaded(id: id)
      } catch {
        logger.error(
          "debug reload failed",
          .error(error)
        )
        return .failure(id: id, reason: String(describing: error))
      }
    }
  }

#endif
