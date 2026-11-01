import AppKit
import Foundation
import KumoLogic
import Network
import Synchronization

/// The app's Mac port: the system wake notification and `NWPathMonitor`.
/// `MacEventBroadcaster` fans each event out to every Account's engine.
///
/// The monitor reports the path it finds at launch too, but only a change from
/// an unsatisfied path to a satisfied one is an event, so launch adds nothing.
@MainActor
final class SystemMacEvents: MacEvents {
  nonisolated private let broadcaster = MacEventBroadcaster()
  private let monitor: NWPathMonitor
  private let logger: KumoLogger

  init(logger: KumoLogger) {
    self.logger = logger
    let monitor = NWPathMonitor()
    self.monitor = monitor
    let broadcaster = self.broadcaster
    let pathStatus = Mutex<NWPath.Status?>(nil)

    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification,
      object: nil,
      queue: nil
    ) { _ in
      logger.info("mac woke")
      broadcaster.send(.woke)
    }

    monitor.pathUpdateHandler = { path in
      let event = pathStatus.withLock { status -> MacEvent? in
        let previous = status
        status = path.status
        guard let previous, previous != .satisfied, path.status == .satisfied else {
          return nil
        }
        return .networkRestored
      }
      if let event {
        logger.info("mac network restored")
        broadcaster.send(event)
      }
    }
    monitor.start(queue: DispatchQueue(label: "dev.ranokay.kumo.network-path"))
  }

  nonisolated func events() -> AsyncStream<MacEvent> {
    broadcaster.events()
  }
}
