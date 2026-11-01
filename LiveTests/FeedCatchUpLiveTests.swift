import Foundation
import KumoLogic
import Testing

extension FeedLiveTests {
  @Test(
    "FEED-2: a forced catch-up brings in changes made meanwhile",
    .scenario("FEED-2")
  )
  func catchUpBringsInChanges() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      // The run folder must be materialized before the signal is held, or the
      // working-set change for a file inside an unknown folder is rejected.
      try await waitForVisiblePath(driveURL(drive, path: runPath))
      let local = try temporaryFile(
        named: "catchup-\(UUID().uuidString.prefix(8)).txt",
        contents: Data("made before the catch-up".utf8)
      )
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let name = local.lastPathComponent

      try app.holdWorkingSetSignal(account: email)
      var released = false
      defer {
        if !released {
          try? app.releaseWorkingSetSignal(account: email)
        }
      }

      try cli.run(["add", runPath, local.path])

      // Read once, immediately after catch-up returns. The live feed may also
      // deliver the change, but `catchup` promises the SDK is up to date as of
      // the call (docs/research/mega-sdk-resume-and-accounts.md), so the row
      // must be in the store without waiting.
      try app.forceCatchUp(account: email)
      let added = try app.readRow(account: email, path: "\(runPath)/\(name)")
      #expect(added.name == name, "catch-up returned before the row was written")

      try app.releaseWorkingSetSignal(account: email)
      released = true

      let url = driveURL(drive, path: "\(runPath)/\(name)")
      let evaluated = try await waitForEvaluate(
        app, url: url, identifier: added.identifier, timeout: 30)
      #expect(evaluated.identifier == added.identifier)
      print("FEED-2: catch-up kept \(url.path) as \(added.identifier)")
    }
  }

  @Test(
    "FEED-3: a forced reload keeps the anchor and later changes reach Finder",
    .scenario("FEED-3")
  )
  func forcedReloadKeepsTheAnchor() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let local = try temporaryFile(
        named: "reload-\(UUID().uuidString.prefix(8)).txt",
        contents: Data("survives a reload".utf8)
      )
      defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
      let name = local.lastPathComponent
      let path = "\(runPath)/\(name)"

      try cli.run(["add", runPath, local.path])
      let added = try await waitForRow(app, account: email, path: path)
      let url = driveURL(drive, path: path)
      try await waitForVisiblePath(url)
      let before = try await waitForEvaluate(
        app, url: url, identifier: added.identifier, timeout: 60)

      let reloadedAt = Date()
      try app.forceReload(account: email)
      let reread = try app.readRow(account: email, path: path)
      #expect(reread.identifier == added.identifier, "the reload changed the identifier")
      #expect(reread.handle == added.handle, "the reload changed the content version")
      let after = try await waitForEvaluate(
        app, url: url, identifier: added.identifier, timeout: 30)
      #expect(
        after.contentVersion == before.contentVersion,
        "the reload changed the content version Finder sees")

      // The reload wrote no epoch change, so a second writer's next change has
      // to reach Finder through the same anchor.
      let renamed = "renamed-\(name)"
      try cli.run(["rename", path, renamed])
      let renamedRow = try await waitForRow(
        app, account: email, path: "\(runPath)/\(renamed)")
      #expect(renamedRow.identifier == added.identifier)
      let renamedURL = driveURL(drive, path: "\(runPath)/\(renamed)")
      let renamedAt = Date()
      _ = try await waitForEvaluate(
        app, url: renamedURL, identifier: added.identifier, timeout: 5)

      let receipt = receiptText(
        reloadedAt: reloadedAt, renamedAt: renamedAt, item: added.identifier)
      try Data(receipt.utf8).write(
        to: LiveConfig.load().resultsURL.appendingPathComponent("FEED-3-reload.txt"),
        options: .atomic
      )
      print(
        "FEED-3: reload at \(ISO8601DateFormatter().string(from: reloadedAt)); "
          + "\(renamedURL.path) reached Finder")
    }
  }

  private func receiptText(reloadedAt: Date, renamedAt: Date, item: String) -> String {
    let formatter = ISO8601DateFormatter()
    return """
      reload \(formatter.string(from: reloadedAt))
      rename \(formatter.string(from: renamedAt))
      item \(item)
      """
  }

}
