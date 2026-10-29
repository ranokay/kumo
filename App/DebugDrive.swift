#if KUMO_DEV
  import Foundation
  import KumoLogic
  import os

  @preconcurrency import FileProvider

  /// Kumo Dev's test Drives. Compiled only into the dev variant.
  @MainActor
  final class DebugDrive {
    static let domainIdentifier = NSFileProviderDomainIdentifier(KumoDev.driveIdentifier)
    static let probeIdentifier = NSFileProviderDomainIdentifier(KumoDev.probeDriveIdentifier)
    static let debugDisplayName = KumoDev.driveDisplayName
    static let probeDisplayName = KumoDev.probeDriveDisplayName

    private static var debugDomain: NSFileProviderDomain {
      NSFileProviderDomain(identifier: domainIdentifier, displayName: debugDisplayName)
    }

    private static var probeDomain: NSFileProviderDomain {
      NSFileProviderDomain(identifier: probeIdentifier, displayName: probeDisplayName)
    }

    private let logger: Logger

    init(logger: Logger) {
      self.logger = logger
    }

    func start(arguments: [String]) async {
      let pid = ProcessInfo.processInfo.processIdentifier
      let domains = (try? await NSFileProviderManager.domains()) ?? []

      if let drive = domains.first(where: { $0.identifier == Self.domainIdentifier }) {
        logger.info(
          "debug drive present id=kumo-debug userEnabled=\(drive.userEnabled, privacy: .public) pid=\(pid, privacy: .public)"
        )
      } else {
        do {
          try await add(Self.debugDomain)
          logger.info("debug drive added id=kumo-debug pid=\(pid, privacy: .public)")
        } catch {
          logger.error(
            "debug drive add failed pid=\(pid, privacy: .public) error=\(String(describing: error), privacy: .public)"
          )
        }
      }

      if arguments.contains("--signal-drive") {
        await signalDebugDrive(pid: pid)
      }

      if arguments.contains("--probe-domain") {
        await probe(pid: pid)
      }

      if let index = arguments.firstIndex(of: "--remove-domain"),
        arguments.indices.contains(index + 1)
      {
        await removeDomain(identifier: arguments[index + 1], pid: pid)
      }
    }

    private func removeDomain(identifier: String, pid: Int32) async {
      let domain = NSFileProviderDomain(
        identifier: NSFileProviderDomainIdentifier(identifier),
        displayName: ""
      )
      do {
        try await remove(domain)
        logger.info(
          "remove domain done id=\(identifier, privacy: .public) pid=\(pid, privacy: .public)")
      } catch {
        logger.error(
          "remove domain failed id=\(identifier, privacy: .public) error=\(String(describing: error), privacy: .public) pid=\(pid, privacy: .public)"
        )
      }
    }

    private func signalDebugDrive(pid: Int32) async {
      guard let manager = NSFileProviderManager(for: Self.debugDomain) else {
        logger.error("debug drive signal failed pid=\(pid, privacy: .public) reason=no manager")
        return
      }
      let logger = self.logger
      for container in [NSFileProviderItemIdentifier.rootContainer, .workingSet] {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          manager.signalEnumerator(for: container) { error in
            if let error {
              logger.error(
                "debug drive signal failed container=\(container.rawValue, privacy: .public) pid=\(pid, privacy: .public) error=\(String(describing: error), privacy: .public)"
              )
            } else {
              logger.info(
                "debug drive signalled container=\(container.rawValue, privacy: .public) pid=\(pid, privacy: .public)"
              )
            }
            continuation.resume()
          }
        }
      }
    }

    private func probe(pid: Int32) async {
      logger.info("probe requested pid=\(pid, privacy: .public)")

      if ((try? await NSFileProviderManager.domains()) ?? []).contains(where: {
        $0.identifier == Self.probeIdentifier
      }) {
        try? await remove(Self.probeDomain)
      }

      do {
        try await add(Self.probeDomain)
        logger.info("probe domain added id=kumo-debug-probe pid=\(pid, privacy: .public)")
      } catch {
        logger.error(
          "probe domain add failed pid=\(pid, privacy: .public) error=\(String(describing: error), privacy: .public)"
        )
        return
      }

      for _ in 0..<40 {
        if let probe = ((try? await NSFileProviderManager.domains()) ?? []).first(where: {
          $0.identifier == Self.probeIdentifier
        }) {
          logger.info(
            "probe domain present id=kumo-debug-probe userEnabled=\(probe.userEnabled, privacy: .public) pid=\(pid, privacy: .public)"
          )
          do {
            try await remove(probe)
            logger.info("probe domain removed pid=\(pid, privacy: .public)")
          } catch {
            logger.error(
              "probe domain remove failed pid=\(pid, privacy: .public) error=\(String(describing: error), privacy: .public)"
            )
          }
          return
        }
        try? await Task.sleep(for: .milliseconds(250))
      }

      logger.error("probe domain did not appear pid=\(pid, privacy: .public)")
    }

    private func add(_ domain: NSFileProviderDomain) async throws {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        NSFileProviderManager.add(domain) { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        }
      }
    }

    private func remove(_ domain: NSFileProviderDomain) async throws {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        NSFileProviderManager.remove(domain) { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        }
      }
    }
  }

  /// The app-group container check. Only Kumo Dev compiles it, and it
  /// overwrites the same two files on every exchange.
  nonisolated struct ContainerCheck: Sendable {
    let variant: Variant
    let logger: Logger

    func recordAnswer() {
      let pid = ProcessInfo.processInfo.processIdentifier
      let receipts = ContainerReceipts(directoryURL: variant.containerCheckURL)

      if let request = try? receipts.read(name: "request") {
        logger.info(
          "app read \(receipts.url(forName: "request").path, privacy: .public) text=\(request, privacy: .public) pid=\(pid, privacy: .public)"
        )
      } else {
        logger.error(
          "app could not read \(receipts.url(forName: "request").path, privacy: .public) pid=\(pid, privacy: .public)"
        )
      }

      if let url = try? receipts.write("pid \(pid) answered", name: "answer") {
        logger.info("app wrote \(url.path, privacy: .public) pid=\(pid, privacy: .public)")
      }
    }
  }
#endif
