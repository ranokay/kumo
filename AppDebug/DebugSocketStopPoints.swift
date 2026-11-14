#if KUMO_DEBUG
  import AppKit
  import Foundation
  import KumoLogic

  /// The named stop points and the local-name read: CONF-2 changes MEGA between
  /// the staged transfer and the copy, and UPLOAD-7 samples the rename signal.
  extension AppRuntime {
    func handleStopPoint(
      id: UUID,
      account: String,
      point: String,
      arm: Bool
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        if arm {
          try await service.armStopPoint(email: account, point: point)
          logger.info("debug armed a stop point", .identifier(point))
          return .stopArmed(id: id)
        }
        try await service.releaseStopPoint(email: account, point: point)
        logger.info("debug released a stop point", .identifier(point))
        return .stopReleased(id: id)
      } catch {
        logger.error("debug stop point failed", .identifier(point), .error(error))
        return .failure(id: id, reason: String(describing: error))
      }
    }

    func handleWaitForStopPoint(
      id: UUID,
      account: String,
      point: String,
      timeout: TimeInterval
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        let reached = try await service.waitForStopPoint(
          email: account, point: point, timeout: timeout)
        guard reached else {
          return .failure(id: id, reason: "the stop point \(point) did not hold")
        }
        logger.info("debug reached a stop point", .identifier(point))
        return .stopped(id: id)
      } catch {
        logger.error("debug stop point wait failed", .identifier(point), .error(error))
        return .failure(id: id, reason: String(describing: error))
      }
    }

    func handleReadLocalName(
      id: UUID,
      account: String,
      identifier: String
    ) async -> DebugAnswer {
      guard let service else { return serviceFailure(id: id) }
      do {
        let name = try await service.localName(email: account, identifier: identifier)
        return .localName(id: id, name: name)
      } catch {
        logger.error("debug local-name read failed", .identifier(identifier))
        return .failure(id: id, reason: String(describing: error))
      }
    }

  }
#endif
