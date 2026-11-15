import Foundation
import KumoLogic
import Testing

/// ADR-0012 and ADR-0013's Transfers rows, Cancel and the Drive's Retry, on a
/// real Drive. Each run works inside its `/Kumo tests/<run id>/` folder, which
/// the runner deletes for good afterwards.
@Suite("Transfers live", .serialized)
struct TransferLiveTests {
  @Test(
    "TRANSFER-4: Cancel on an upload leaves the file unsynced with MEGA's Version, and Retry restarts it",
    .scenario("TRANSFER-4")
  )
  func cancelAnUploadAndRetryIt() async throws {
    try await withLiveApp { app, email, run, mega in
      let folder = try await runFolder(app, email: email, run: run)
      let name = "transfer-cancel.txt"
      let path = "\(folder.path)/\(name)"
      let url = folder.url.appendingPathComponent(name)
      let source = try app.placeSource(Data("the first save".utf8), name: name)
      try app.placeItem(account: email, path: path, source: source, kind: "file")
      let uploaded = try await waitForUploadRow(app, account: email, path: path)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: uploaded.identifier, uploaded: true, timeout: 120)
      let oldHandle = try #require(MegaHandle(hex: uploaded.handle))
      let versionsBefore = try await mega.versions(of: oldHandle)
      #expect(versionsBefore.first?.handle == oldHandle, "MEGA did not hold the first Version")

      try app.setUploadSpeed(account: email, bytesPerSecond: 32 * 1024)
      let edit = try app.placeLargeSource(named: name, megabytes: 8)
      try app.placeItem(account: email, path: path, source: edit, kind: "file")
      _ = try await waitForTransfers(app, account: email, timeout: 120) { snapshot in
        snapshot.live.contains {
          $0.item == uploaded.identifier && $0.direction == .upload
        }
      }
      let notificationsBefore = try app.deliveredNotifications().notifications.count

      try app.cancelTransfer(account: email, item: uploaded.identifier, kind: "upload")
      let cancelled = try await waitForTransfers(app, account: email, timeout: 120) { snapshot in
        snapshot.failed.contains { group in
          group.rows.contains { $0.item == uploaded.identifier }
        }
      }
      let group = try #require(cancelled.failed.first)
      let failedRow = try #require(group.rows.first { $0.item == uploaded.identifier })
      #expect(failedRow.reason == "Upload cancelled")
      #expect(failedRow.showsCancel == false)

      // The file stays on the Mac, unsynced, with MEGA's previous Version.
      #expect(FileManager.default.fileExists(atPath: url.path))
      _ = try await waitForUploadedItem(
        app, url: url, identifier: uploaded.identifier, uploaded: false, timeout: 60)
      let rowAfterCancel = try app.readRow(account: email, path: path)
      #expect(rowAfterCancel.handle == uploaded.handle, "the cancel committed a new Version")
      let versionsAfterCancel = try await mega.versions(of: oldHandle)
      #expect(
        versionsAfterCancel.first?.handle == oldHandle,
        "MEGA's current Version changed while the upload was cancelled"
      )
      let notificationsAfter = try app.deliveredNotifications().notifications.count
      #expect(
        notificationsAfter == notificationsBefore,
        "cancelling an upload posted a notification"
      )

      try app.setUploadSpeed(account: email, bytesPerSecond: 0)
      try app.retryFailedUploads(account: email)
      _ = try await waitForTransfers(app, account: email, timeout: 180) { snapshot in
        snapshot.failed.isEmpty
      }
      _ = try await waitForUploadedItem(
        app, url: url, identifier: uploaded.identifier, uploaded: true, timeout: 180)
      let rowAfterRetry = try await waitForUploadRow(app, account: email, path: path) {
        row in
        row.handle != uploaded.handle
      }
      let newHandle = try #require(MegaHandle(hex: rowAfterRetry.handle))
      let versionsAfterRetry = try await mega.versions(of: newHandle)
      #expect(versionsAfterRetry.first?.handle == newHandle)
      #expect(versionsAfterRetry.count > versionsBefore.count, "MEGA kept no earlier Version")
      print("TRANSFER-4: cancelled \(uploaded.identifier), retried to \(rowAfterRetry.handle)")
    }
  }

  @Test(
    "TRANSFER-2: Failed uploads group by Drive and one Retry restarts them all",
    .scenario("TRANSFER-2")
  )
  func oneRetryRestartsEveryFailedUpload() async throws {
    try await withLiveApp { app, email, run, _ in
      let folder = try await runFolder(app, email: email, run: run)
      let names = ["transfer-batch-1.txt", "transfer-batch-2.txt"]
      var identifiers: [String: String] = [:]
      for name in names {
        let path = "\(folder.path)/\(name)"
        let source = try app.placeSource(Data("first version of \(name)".utf8), name: name)
        try app.placeItem(account: email, path: path, source: source, kind: "file")
        let row = try await waitForUploadRow(app, account: email, path: path)
        identifiers[name] = row.identifier
      }
      try app.setUploadSpeed(account: email, bytesPerSecond: 32 * 1024)
      for name in names {
        let edit = try app.placeLargeSource(named: name, megabytes: 4)
        try app.placeItem(
          account: email, path: "\(folder.path)/\(name)", source: edit, kind: "file")
      }
      _ = try await waitForTransfers(app, account: email, timeout: 120) { snapshot in
        let live = Set(snapshot.live.filter { $0.direction == .upload }.map(\.item))
        return Set(identifiers.values).isSubset(of: live)
      }
      for name in names {
        let identifier = try #require(identifiers[name])
        try app.cancelTransfer(account: email, item: identifier, kind: "upload")
      }
      let failed = try await waitForTransfers(app, account: email, timeout: 120) { snapshot in
        snapshot.failed.contains { group in
          group.rows.count == names.count
        }
      }
      #expect(failed.failed.count == 1, "the failed uploads did not form one Drive group")
      let group = try #require(failed.failed.first)
      #expect(group.rows.count == names.count)
      #expect(Set(group.rows.map(\.item)) == Set(identifiers.values))

      try app.setUploadSpeed(account: email, bytesPerSecond: 0)
      let retried = try app.retryFailedUploads(account: email)
      #expect(retried == names.count, "the Drive's Retry covered \(retried) of the rows")
      _ = try await waitForTransfers(app, account: email, timeout: 180) { snapshot in
        snapshot.failed.isEmpty
      }
      for name in names {
        let url = folder.url.appendingPathComponent(name)
        _ = try await waitForUploadedItem(
          app, url: url, identifier: identifiers[name], uploaded: true, timeout: 120)
      }
      print("TRANSFER-2: one Retry restarted \(names.count) failed uploads")
    }
  }

  @Test(
    "TRANSFER-5: Cancel on an opened download leaves a Placeholder and a Cancelled row",
    .scenario("TRANSFER-5")
  )
  func cancelAnOpenedDownload() async throws {
    try await withLiveApp { app, email, run, _ in
      let folder = try await runFolder(app, email: email, run: run)
      let name = "transfer-download.bin"
      let path = "\(folder.path)/\(name)"
      let url = folder.url.appendingPathComponent(name)
      let source = try app.placeLargeSource(named: name, megabytes: 64)
      try app.placeItem(account: email, path: path, source: source, kind: "file")
      let uploaded = try await waitForUploadRow(app, account: email, path: path)
      _ = try await waitForUploadedItem(
        app, url: url, identifier: uploaded.identifier, uploaded: true, timeout: 300)
      try app.evict(account: email, path: path)
      try await waitForDownloaded(app, url: url, downloaded: false, timeout: 120)

      // A reader opening the Placeholder makes the system call fetchContents.
      // The cap keeps the download running until the Cancel lands.
      try app.setDownloadSpeed(account: email, bytesPerSecond: 256 * 1024)
      let opener = OpenedApp()
      defer { opener.quit() }
      try opener.openWithTextEdit(url)
      _ = try await waitForTransfers(app, account: email, timeout: 120) { snapshot in
        snapshot.live.contains {
          $0.item == uploaded.identifier && $0.direction == .download
        }
      }
      try app.cancelTransfer(account: email, item: uploaded.identifier, kind: "download")
      // A reader still closing can ask for the file again. The Cancel applies
      // to each call; once the reader is gone the file stays a Placeholder.
      opener.quit()
      var quiet = 0
      let deadline = Date().addingTimeInterval(60)
      while Date() < deadline {
        let snapshot = try app.transfers(account: email).snapshot
        if snapshot.live.contains(where: {
          $0.item == uploaded.identifier && $0.direction == .download
        }) {
          try app.cancelTransfer(
            account: email, item: uploaded.identifier, kind: "download")
          quiet = 0
        } else {
          quiet += 1
          if quiet >= 5, try app.evaluate(path: url).isDownloaded == false {
            break
          }
        }
        try await Task.sleep(for: .milliseconds(200))
      }
      try app.setDownloadSpeed(account: email, bytesPerSecond: 0)

      try await waitForDownloaded(app, url: url, downloaded: false, timeout: 120)
      let transfers = try await waitForTransfers(app, account: email, timeout: 120) {
        snapshot in
        snapshot.history.contains {
          $0.item == uploaded.identifier && $0.outcome == .cancelled
        }
      }
      #expect(
        transfers.history.contains {
          $0.item == uploaded.identifier && $0.outcome == .cancelled
        },
        "the cancelled download never reached the history"
      )
      #expect(
        try app.evaluate(path: url).isDownloaded == false,
        "the cancelled download left bytes on disk"
      )
      print("TRANSFER-5: cancelled \(uploaded.identifier), still a Placeholder")
    }
  }

  @Test(
    "UPLOAD-6: each File Provider error code reaches Finder, whose text is recorded",
    .scenario("UPLOAD-6")
  )
  func uploadErrorCodes() async throws {
    try await withLiveApp { app, email, run, _ in
      let folder = try await runFolder(app, email: email, run: run)
      let codes: [SocketUploadFailureCode] = [
        .serverUnreachable, .notAuthenticated, .insufficientQuota, .cannotSynchronize,
      ]
      var evidence: [String] = []
      for code in codes {
        try app.refuseUploads(account: email, code: code)
        let name = "upload6-\(code.rawValue).txt"
        let path = "\(folder.path)/\(name)"
        let url = folder.url.appendingPathComponent(name)
        let source = try app.placeSource(Data("UPLOAD-6 \(code.rawValue)".utf8), name: name)
        try app.placeItem(account: email, path: path, source: source, kind: "file")
        try await waitForVisiblePath(url)
        // The refusal answers the call at once; the item stays on disk and
        // unsynced, which is what fileproviderd holds for Finder to show.
        _ = try await waitForUploadedItem(
          app, url: url, uploaded: false, timeout: 60)
        let item = try app.evaluate(path: url)
        evidence.append("\(code.rawValue): \(item.fields["isUploaded"] ?? "nil")")
        try Data(
          """
          \(code.rawValue)
          isUploaded = \(item.fields["isUploaded"] ?? "nil")
          isDownloaded = \(item.fields["isDownloaded"] ?? "nil")
          filename = \(item.filename ?? "nil")
          """.utf8
        ).write(
          to: app.config.resultsURL.appendingPathComponent(
            "UPLOAD-6-\(code.rawValue).txt"),
          options: .atomic
        )
      }
      try app.refuseUploads(account: email, code: nil)
      print("UPLOAD-6: \(evidence.joined(separator: ", "))")
    }
  }

  /// The run's own folder under `/Kumo tests/`, created by the runner and
  /// deleted for good after the test.
  private struct RunFolder {
    let path: String
    let url: URL
  }

  private func runFolder(
    _ app: LiveApp,
    email: String,
    run: MegaNode
  ) async throws -> RunFolder {
    let drive = try app.driveFolder(for: email)
    let path = "/Kumo tests/\(run.name)"
    _ = try await waitForUploadRow(app, account: email, path: path)
    let url = uploadDriveURL(drive, path)
    try await waitForVisiblePath(url)
    return RunFolder(path: path, url: url)
  }

  private func waitForTransfers(
    _ app: LiveApp,
    account: String,
    timeout: TimeInterval,
    where predicate: (TransfersSnapshot) -> Bool
  ) async throws -> TransfersSnapshot {
    let deadline = Date().addingTimeInterval(timeout)
    var last = DebugTransfers(account: account, live: [], failed: [], history: [])
    while Date() < deadline {
      last = try app.transfers(account: account)
      let snapshot = last.snapshot
      if predicate(snapshot) {
        return snapshot
      }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw LiveFailure.unexpected(
      "the Transfers rows never matched; last: "
        + "\(last.live.map(\.name)) failed \(last.failed.map(\.name))"
    )
  }

  private func waitForDownloaded(
    _ app: LiveApp,
    url: URL,
    downloaded: Bool,
    timeout: TimeInterval
  ) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.evaluate(path: url).isDownloaded == downloaded {
        return
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "\(url.path) never became \(downloaded ? "downloaded" : "a Placeholder")"
    )
  }
}

extension DebugTransfers {
  /// The same model input the app builds from its engines.
  var snapshot: TransfersSnapshot {
    TransfersModel.snapshot(
      TransfersInput(
        live: live.map { row in
          LiveTransfer(
            account: row.account,
            item: row.item,
            name: row.name,
            direction: TransferDirection(rawValue: row.direction) ?? .upload,
            transferred: row.transferred,
            total: row.total,
            state: {
              if let reason = row.reason { return .waiting(reason: reason) }
              switch row.state {
              case "download": return .downloading
              case "stream": return .streaming
              case "downloading": return .downloading
              case "streaming": return .streaming
              case let value where value.hasPrefix("waiting:"):
                return .waiting(reason: String(value.dropFirst("waiting:".count)))
              default: return .uploading
              }
            }(),
            keepsDownloaded: row.keepsDownloaded
          )
        },
        failed: failed.map { row in
          FailedTransferInput(
            account: row.account,
            item: row.item,
            name: row.name,
            reason: row.reason,
            code: SocketUploadFailureCode(rawValue: row.code) ?? .cannotSynchronize,
            date: Date(timeIntervalSince1970: row.date)
          )
        },
        history: history.map { row in
          TransferHistoryRow(
            account: row.account,
            item: row.item,
            name: row.name,
            direction: TransferDirection(rawValue: row.direction) ?? .download,
            outcome: TransferHistoryOutcome(rawValue: row.outcome) ?? .finished,
            date: Date(timeIntervalSince1970: row.date)
          )
        },
        now: Date()
      )
    )
  }
}
