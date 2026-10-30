#if KUMO_DEBUG
  import Foundation
  import KumoLogic
  import os

  /// Kumo Dev's debug socket. It sits beside `kumo.sock` in the app group and
  /// answers the live runner's typed commands. The handler may wait for minutes,
  /// so the socket queue blocks on one request at a time.
  final class DebugSocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (DebugRequest) async -> DebugAnswer

    private let server: UnixSocketServer<DebugMessage>
    private let logger: Logger

    init(path: URL, authorizer: DebugAuthorizer, handler: @escaping Handler) throws {
      let logger = Logger(subsystem: Variant.logSubsystem(), category: "debug-socket")
      self.logger = logger
      self.server = try UnixSocketServer<DebugMessage>(path: path, timeout: 30) {
        [logger, authorizer] message in
        guard case .request(let envelope) = message else { return [] }
        let request = envelope.request
        guard authorizer.isAuthorized(envelope) else {
          logger.error(
            "debug socket rejected command=\(request.commandName, privacy: .public) reason=unauthorized"
          )
          return [.answer(.failure(id: request.requestID, reason: "unauthorized"))]
        }
        logger.info(
          "debug socket received command=\(request.commandName, privacy: .public) id=\(request.requestID.uuidString, privacy: .public)"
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
          "debug socket answered command=\(request.commandName, privacy: .public) id=\(request.requestID.uuidString, privacy: .public)"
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
        logger.info(
          "app macos27Path=true forcedMacOS26=\(forceMacOS26, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
      } else {
        logger.info(
          "app macos27Path=false forcedMacOS26=\(forceMacOS26, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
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
          "debug sign-in path=\(result.path.rawValue, privacy: .public) domain=\(result.record.domainIdentifier, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
        return .signedIn(id: id, email: result.record.email, path: result.path)
      } catch {
        logger.error(
          "debug sign-in failed error=\(String(describing: error), privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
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
          "debug wait until stable elapsed=\(report.elapsed, privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
        )
        return .stable(id: id, elapsed: report.elapsed)
      } catch {
        logger.error(
          "debug wait until stable failed error=\(String(describing: error), privacy: .public) pid=\(ProcessInfo.processInfo.processIdentifier, privacy: .public)"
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
  }

  enum AccountLookupError: Error, CustomStringConvertible {
    case missing(String)

    var description: String {
      switch self {
      case .missing(let email): return "no Account for \(email)"
      }
    }
  }

  extension AccountService {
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
