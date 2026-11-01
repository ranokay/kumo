#if KUMO_DEBUG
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

    @MainActor
    func handleDebug(_ request: DebugRequest) async -> DebugAnswer {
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
      case .holdWorkingSetSignal(let id, let account):
        return await handleWorkingSetSignal(id: id, account: account, hold: true)
      case .releaseWorkingSetSignal(let id, let account):
        return await handleWorkingSetSignal(id: id, account: account, hold: false)
      case .forceCatchUp(let id, let account):
        return await handleForceCatchUp(id: id, account: account)
      case .forceReload(let id, let account):
        return await handleForceReload(id: id, account: account)
      }
    }

    private func serviceFailure(id: UUID) -> DebugAnswer {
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
        guard let row = try await service.readRow(email: account, path: path) else {
          return .failure(id: id, reason: "no item-store row at \(path)")
        }
        return .row(id: id, row: DebugRow(row))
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

  enum AccountLookupError: Error, CustomStringConvertible {
    case missing(String)
    case missingItem(String)

    var description: String {
      switch self {
      case .missing(let email): return "no Account for \(email)"
      case .missingItem(let path): return "no item at \(path)"
      }
    }
  }

  extension AccountService {
    /// Finder's Remove Download, driven by a live test through the debug
    /// socket. Release Kumo never asks: the system evicts on its own.
    func evictItem(email: String, path: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      let engine = engine(for: record)
      guard let row = try await engine.readRow(at: path) else {
        throw AccountLookupError.missingItem(path)
      }
      try await engine.evictItem(row.identifier)
    }

    func account(email: String) -> AccountRecord? {
      accounts().first { $0.email == email }
    }

    func isSignedIn(email: String) async -> Bool {
      guard let record = account(email: email) else { return false }
      return await engine(for: record).isSignedIn
    }

    func domainStates() async throws -> [FileProviderDomainState] {
      try await fileProvider.domainStates()
    }

    func waitUntilStable(email: String, timeout: TimeInterval) async throws
      -> AccountEngine.StabilityReport
    {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return try await engine(for: record).waitUntilStable(timeout: timeout)
    }

    func readRow(email: String, path: String) async throws -> StoredItem? {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      return try await engine(for: record).readRow(at: path)
    }

    /// Runs the production wake/network catch-up for one Account.
    func catchUp(email: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      try await engine(for: record).forceCatchUp()
    }

    /// Re-reads the tree and reconciles the store, as a server-forced reload
    /// does.
    func reload(email: String) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      try await engine(for: record).forceReload()
    }

    /// Holds or releases the Drive's working-set signal. A live test uses it as
    /// a named stop point while it makes several changes.
    func setWorkingSetSignalHeld(email: String, held: Bool) async throws {
      guard let record = account(email: email) else {
        throw AccountLookupError.missing(email)
      }
      let engine = engine(for: record)
      if held {
        await engine.holdWorkingSetSignal()
      } else {
        await engine.releaseWorkingSetSignal()
      }
    }

    /// Signs the Account in or resumes the one the registry already holds. The
    /// password is used only for a new sign-in and is never stored.
    func debugSignIn(email: String, password: String) async throws -> (
      record: AccountRecord, path: DebugSignInPath
    ) {
      if let record = account(email: email) {
        if await isSignedIn(email: email) {
          return (record, .resumed)
        }
        try await resume(record) { _ in
          // The debug socket does not report fetch progress.
        }
        return (record, .resumed)
      }
      let record = try await signIn(email: email, password: password) { _ in
        // The debug socket does not report fetch progress.
      }
      return (record, .signedIn)
    }
  }
#endif
