#if KUMO_DEV
  import Foundation
  import KumoLogic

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

    private let logger: KumoLogger

    init(logger: KumoLogger) {
      self.logger = logger
    }

    func start(arguments: [String]) async {
      let domains = (try? await NSFileProviderManager.domains()) ?? []

      if let drive = domains.first(where: { $0.identifier == Self.domainIdentifier }) {
        logger.info("debug drive present", .flag(drive.userEnabled))
      } else {
        do {
          try await add(Self.debugDomain)
          logger.info("debug drive added")
        } catch {
          logger.error(
            "debug drive add failed",
            .error(domain: "fileprovider", code: 0, description: String(describing: error))
          )
        }
      }

      if arguments.contains("--signal-drive") {
        await signalDebugDrive()
      }

      if arguments.contains("--probe-domain") {
        await probe()
      }

      if let index = arguments.firstIndex(of: "--remove-domain"),
        arguments.indices.contains(index + 1)
      {
        await removeDomain(identifier: arguments[index + 1])
      }
    }

    private func removeDomain(identifier: String) async {
      let domain = NSFileProviderDomain(
        identifier: NSFileProviderDomainIdentifier(identifier),
        displayName: ""
      )
      do {
        try await remove(domain)
        logger.info("remove domain done", .identifier(identifier))
      } catch {
        logger.error(
          "remove domain failed",
          .identifier(identifier),
          .error(domain: "fileprovider", code: 0, description: String(describing: error))
        )
      }
    }

    private func signalDebugDrive() async {
      guard let manager = NSFileProviderManager(for: Self.debugDomain) else {
        logger.error(
          "debug drive signal failed",
          .error(domain: "fileprovider", code: 0, description: "no manager"))
        return
      }
      let logger = self.logger
      for container in [NSFileProviderItemIdentifier.rootContainer, .workingSet] {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          manager.signalEnumerator(for: container) { error in
            if let error {
              logger.error(
                "debug drive signal failed",
                .identifier(container.rawValue),
                .error(domain: "fileprovider", code: 0, description: String(describing: error))
              )
            } else {
              logger.info("debug drive signalled", .identifier(container.rawValue))
            }
            continuation.resume()
          }
        }
      }
    }

    private func probe() async {
      logger.info("probe requested")

      if ((try? await NSFileProviderManager.domains()) ?? []).contains(where: {
        $0.identifier == Self.probeIdentifier
      }) {
        try? await remove(Self.probeDomain)
      }

      do {
        try await add(Self.probeDomain)
        logger.info("probe domain added")
      } catch {
        logger.error(
          "probe domain add failed",
          .error(domain: "fileprovider", code: 0, description: String(describing: error))
        )
        return
      }

      for _ in 0..<40 {
        if let probe = ((try? await NSFileProviderManager.domains()) ?? []).first(where: {
          $0.identifier == Self.probeIdentifier
        }) {
          logger.info("probe domain present", .flag(probe.userEnabled))
          do {
            try await remove(probe)
            logger.info("probe domain removed")
          } catch {
            logger.error(
              "probe domain remove failed",
              .error(domain: "fileprovider", code: 0, description: String(describing: error))
            )
          }
          return
        }
        try? await Task.sleep(for: .milliseconds(250))
      }

      logger.error("probe domain did not appear")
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
    let logger: KumoLogger

    func recordAnswer() {
      let receipts = ContainerReceipts(directoryURL: variant.containerCheckURL)

      if let request = try? receipts.read(name: "request") {
        logger.info(
          "app read the container-check request",
          .path(receipts.url(forName: "request").path),
          .answer(request)
        )
      } else {
        logger.error(
          "app could not read the container-check request",
          .path(receipts.url(forName: "request").path)
        )
      }

      if let url = try? receipts.write(
        "pid \(ProcessInfo.processInfo.processIdentifier) answered", name: "answer")
      {
        logger.info("app wrote the container-check answer", .path(url.path))
      }
    }
  }
#endif
