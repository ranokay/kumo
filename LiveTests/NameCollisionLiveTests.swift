// Three live scenarios with the real fileproviderd share this file.
// swiftlint:disable file_length

import Foundation
import KumoLogic
import Testing

/// ADR-0005 through the real fileproviderd: a Mac file whose name MEGA has is
/// bounced before its upload, two names that clash only on the Mac both show
/// and the system's rename reaches MEGA, and a folder merges into MEGA's folder
/// (CONF-10, CONF-11, CONF-13).
@Suite("Name collisions live", .serialized)
struct NameCollisionLiveTests {
  @Test(
    "CONF-10: a new file whose name MEGA has is bounced, and both files survive",
    .scenario("CONF-10")
  )
  func aNewFileWhoseNameMegaHas() async throws {  // swiftlint:disable:this function_body_length
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let runURL = driveURL(drive, runPath)
      try await waitForVisiblePath(runURL)
      // Fileproviderd keeps a folder it has enumerated as a stable snapshot, so
      // the import below calls `createItem` directly instead of enumerating the
      // folder and learning about MEGA's file first.
      _ = try? FileManager.default.contentsOfDirectory(atPath: runURL.path)
      try await Task.sleep(for: .seconds(2))

      let name = "conflict-\(UUID().uuidString.prefix(8)).txt"
      let megaBytes = Data("MEGA's copy \(UUID().uuidString)".utf8)
      let megaSource = try temporaryFile(named: name, contents: megaBytes)
      defer { try? FileManager.default.removeItem(at: megaSource.deletingLastPathComponent()) }

      try app.holdWorkingSetSignal(account: email)
      var released = false
      defer {
        if !released {
          try? app.releaseWorkingSetSignal(account: email)
        }
      }

      try cli.run(["add", runPath, megaSource.path])
      // The app's action-packet channel is not part of this scenario. A
      // forced reload is the production path that re-reads MEGA's tree.
      try await app.forceReload(account: email)
      let megaRow = try await waitForRow(app, account: email, path: "\(runPath)/\(name)")
      let megaHandle = try #require(MegaHandle(hex: megaRow.handle))
      // The working-set signal is held, so Finder has not learned about MEGA's
      // file; the store row above is Kumo's only copy. Placing the local file
      // therefore reaches `createItem`, not an existing placeholder.
      print(
        "CONF-10: the store held \(name) as \(megaRow.identifier) while Finder had not shown it")

      let macBytes = Data("the Mac's copy \(UUID().uuidString) \(UUID().uuidString)".utf8)
      // A coordinated write from the app waits for the folder to settle, and
      // the held working-set signal keeps it from settling. The unsandboxed
      // runner writes the file as Finder's import does: an out-of-band create
      // fileproviderd turns into `createItem`.
      try macBytes.write(to: runURL.appendingPathComponent(name))

      // The system renames the Mac's file to a free name and retries the
      // create. Nothing is uploaded under the taken name.
      let bounced = try await waitForBouncedName(
        at: runURL, taken: name, timeout: 180)
      try app.releaseWorkingSetSignal(account: email)
      released = true

      // The system may bounce either item. Learn which name belongs to the Mac's
      // file and which to MEGA's before asserting.
      let settled = try await waitForBounceSettled(
        app, account: email, runPath: runPath, name: name, bounced: bounced,
        megaIdentifier: megaRow.identifier, timeout: 120)
      let bouncedRow = settled.row
      #expect(bouncedRow.handle != megaRow.handle, "the Mac's file became a Version of MEGA's")
      #expect(bouncedRow.size == Int64(macBytes.count))
      _ = try await waitForVisibleItem(
        app, url: runURL.appendingPathComponent(settled.megaName), name: settled.megaName,
        timeout: 120)
      _ = try await waitForVisibleItem(
        app, url: runURL.appendingPathComponent(bouncedRow.name), name: bouncedRow.name,
        timeout: 120)

      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(settled.megaName)"), "MEGA lost its file")
      #expect(listed.contains("name=\(bouncedRow.name)"), "MEGA does not hold the bounced file")
      let originalVersions = try cli.run(["versions", "\(runPath)/\(settled.megaName)"])
      #expect(versionCount(originalVersions) == 1, "MEGA's file gained a Version")
      let bouncedVersions = try cli.run(["versions", "\(runPath)/\(bouncedRow.name)"])
      #expect(versionCount(bouncedVersions) == 1, "the Mac's file gained a Version")
      let original = try await mega.node(megaHandle)
      #expect(original.name == settled.megaName)
      #expect(original.parent == run.handle)
      #expect(original.size == Int64(megaBytes.count))
      print(
        "CONF-10: fileproviderd renamed \(settled.renamedProviderItem ? "MEGA's item" : "the Mac's file") to \(bounced); MEGA holds both, one Version each"
      )
    }
  }

  @Test(
    "CONF-11: names that clash only on the Mac both show, and the system's rename reaches MEGA",
    .scenario("CONF-11")
  )
  func namesThatClashOnlyOnTheMac() async throws {
    try await withLiveApp { app, email, run, _ in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let runURL = driveURL(drive, runPath)
      try await waitForVisiblePath(runURL)
      let suffix = UUID().uuidString.prefix(8)

      try await checkPair(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        label: "case",
        first: "Case-\(suffix).txt",
        second: "case-\(suffix).txt"
      )
      try await checkPair(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        label: "normalization",
        first: "cafe\u{0301}-\(suffix).txt",
        second: "café-\(suffix).txt",
        secondByRename: true
      )
      try await checkExactDuplicate(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        name: "duplicate-\(suffix).txt"
      )
    }
  }

  @Test(
    "CONF-13: a local folder merges into MEGA's folder of the same name",
    .scenario("CONF-13")
  )
  func aFolderMergesWithMega() async throws {  // swiftlint:disable:this function_body_length
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let runURL = driveURL(drive, runPath)
      try await waitForVisiblePath(runURL)

      let folder = "merged-\(UUID().uuidString.prefix(8))"
      let cloudBytes = Data("MEGA's file in the folder \(UUID().uuidString)".utf8)
      let cloudSource = try temporaryFile(named: "mega.txt", contents: cloudBytes)
      defer { try? FileManager.default.removeItem(at: cloudSource.deletingLastPathComponent()) }

      try app.holdWorkingSetSignal(account: email)
      var released = false
      defer {
        if !released {
          try? app.releaseWorkingSetSignal(account: email)
        }
      }
      try cli.run(["mkdir", runPath, folder])
      try cli.run(["add", "\(runPath)/\(folder)", cloudSource.path])
      let cloudFolder = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folder)")
      let cloudFile = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folder)/mega.txt")

      let localSource = try app.placeSource(
        Data("the Mac's file in its own folder".utf8), name: "local.txt")
      defer { try? FileManager.default.removeItem(at: localSource.deletingLastPathComponent()) }
      try app.placeItem(
        account: email, path: "\(runPath)/\(folder)", source: nil, kind: "folder")
      let merged = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folder)")
      #expect(
        merged.identifier == cloudFolder.identifier,
        "the Mac's folder did not merge into MEGA's folder")
      try app.placeItem(
        account: email,
        path: "\(runPath)/\(folder)/local.txt",
        source: localSource,
        kind: "file"
      )
      let localRow = try await waitForRow(
        app, account: email, path: "\(runPath)/\(folder)/local.txt")
      try app.releaseWorkingSetSignal(account: email)
      released = true
      _ = try await waitForVisibleItem(
        app, url: runURL.appendingPathComponent(folder), name: folder, timeout: 120)

      let inFolder = try cli.run(["list", "\(runPath)/\(folder)"])
      #expect(inFolder.contains("name=mega.txt"), "MEGA lost its file in the folder")
      #expect(inFolder.contains("name=local.txt"), "the Mac's file did not land in the folder")
      #expect(
        inFolder.contains("name=mega.txt") && inFolder.contains("handle=0x\(cloudFile.handle)"),
        "MEGA's file changed handle")
      let versions = try cli.run(["versions", "\(runPath)/\(folder)/mega.txt"])
      #expect(versionCount(versions) == 1, "the merge made a Version of MEGA's file")
      let downloaded = FileManager.default.temporaryDirectory
        .appendingPathComponent("kumo-merged-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: downloaded) }
      let cloudHandle = try #require(MegaHandle(hex: cloudFile.handle))
      try await mega.download(cloudHandle, as: MegaDownloadToken(), to: downloaded) { _ in
        // The merge only needs the bytes.
      }
      #expect(try Data(contentsOf: downloaded) == cloudBytes, "MEGA's file bytes changed")
      #expect(localRow.parent == cloudFolder.identifier)
      print(
        "CONF-13: \(folder) merged under \(cloudFolder.identifier); MEGA holds mega.txt and local.txt"
      )
    }
  }
}

extension NameCollisionLiveTests {
  // One pair of MEGA names that differ only by the Mac's rule. The working set
  // makes both reach Finder; fileproviderd must rename one, and that rename
  // must reach MEGA without the test asking for it.
  // swiftlint:disable:next function_body_length function_parameter_count
  private func checkPair(
    _ app: LiveApp,
    cli: MegaCLI,
    email: String,
    runPath: String,
    runURL: URL,
    label: String,
    first: String,
    second: String,
    secondByRename: Bool = false
  ) async throws {
    let firstSource = try temporaryFile(
      named: first, contents: Data("\(label) first \(UUID().uuidString)".utf8))
    let secondSource = try temporaryFile(
      named: secondByRename ? "renamed-\(UUID().uuidString.prefix(8)).txt" : second,
      contents: Data("\(label) second \(UUID().uuidString)".utf8))
    defer {
      try? FileManager.default.removeItem(at: firstSource.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: secondSource.deletingLastPathComponent())
    }
    let addOutput = try cli.run(["add", runPath, firstSource.path])
    print("CONF-11 \(label): \(addOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
    let runRow = try await waitForRow(app, account: email, path: runPath)
    print(
      "CONF-11 \(label): store's run folder \(runRow.identifier) handle \(runRow.handle); MEGA's run folder \(try cli.run(["list", runPath]).split(separator: "\n").first { $0.contains("kind=folder") } ?? "-")"
    )
    try await app.forceReload(account: email)
    let firstRow = try await waitForRow(
      app, account: email, anyOf: spellings(of: first))
    print("CONF-11 \(label): the store named the first file \(firstRow.name)")
    let secondRow: DebugRow
    if secondByRename {
      // An upload of the second spelling would become a Version: the SDK's
      // `getovnode` folds names to NFC. A rename sends NFC without that lookup.
      let temporary = secondSource.lastPathComponent
      let secondOutput = try cli.run(["add", runPath, secondSource.path])
      print(
        "CONF-11 \(label): \(secondOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
      _ = try await waitForRow(app, account: email, path: "\(runPath)/\(temporary)")
      let renameOutput = try cli.run(["rename", "\(runPath)/\(temporary)", second])
      print(
        "CONF-11 \(label): \(renameOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
      try await app.forceReload(account: email)
      secondRow = try await waitForRow(
        app, account: email, anyOf: spellings(of: second))
      print("CONF-11 \(label): the store named the renamed file \(secondRow.name)")
    } else {
      let secondOutput = try cli.run(["add", runPath, secondSource.path])
      print(
        "CONF-11 \(label): \(secondOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
      try await app.forceReload(account: email)
      secondRow = try await waitForRow(
        app, account: email, anyOf: spellings(of: second))
      print("CONF-11 \(label): the store named the second file \(secondRow.name)")
    }
    let rows = [firstRow, secondRow]

    let byIdentifier = try await waitForBothRows(
      app, at: runURL, identifiers: rows.map(\.identifier), timeout: 180)
    #expect(
      byIdentifier[firstRow.identifier] != nil && byIdentifier[secondRow.identifier] != nil,
      "Finder did not show both items of the \(label) pair")
    print(
      "CONF-11 \(label): store names \(rows.map(\.name)); Finder names \(byIdentifier.mapValues(\.item.filename))"
    )

    guard
      let bounced = rows.first(where: { row in
        guard let entry = byIdentifier[row.identifier] else { return false }
        return entry.item.filename != row.name
      })
    else {
      // Both items show, and fileproviderd chose to keep both names. Kumo has
      // no rename to apply, which is what this run records.
      print("CONF-11 \(label): fileproviderd renamed neither item")
      return
    }
    let observed = try #require(byIdentifier[bounced.identifier]?.item.filename)
    let settled = try await waitForRow(
      app, account: email, identifier: bounced.identifier
    ) { $0.name == observed }
    #expect(settled.handle == bounced.handle, "the system's rename changed the handle")
    #expect(settled.identifier == bounced.identifier)
    let untouched = try #require(rows.first { $0.identifier != bounced.identifier })
    let stillThere = try await waitForRow(
      app, account: email, path: "\(runPath)/\(untouched.name)")
    #expect(stillThere.identifier == untouched.identifier)
    #expect(stillThere.handle == untouched.handle)

    let listed = try cli.run(["list", runPath])
    #expect(listed.contains("name=\(observed)"), "the system's rename never reached MEGA")
    #expect(listed.contains("name=\(untouched.name)"))
    let versions = try cli.run(["versions", "\(runPath)/\(observed)"])
    #expect(versionCount(versions) == 1, "the system's rename made a Version")

    try await Task.sleep(for: .seconds(5))
    let stable = try await waitForRow(
      app, account: email, identifier: bounced.identifier)
    #expect(stable.name == observed, "a rename loop followed")
    let other = try await waitForRow(
      app, account: email, identifier: untouched.identifier)
    #expect(other.name == untouched.name, "the other item's name changed")
    print(
      "CONF-11 \(label): fileproviderd renamed \(bounced.name) to \(observed); MEGA holds it with handle \(bounced.handle)"
    )
  }

  // MEGA allows two files with exactly the same name. The store keeps both
  // rows; fileproviderd must bounce one, and that rename must reach MEGA.
  // swiftlint:disable:next function_body_length function_parameter_count
  private func checkExactDuplicate(
    _ app: LiveApp,
    cli: MegaCLI,
    email: String,
    runPath: String,
    runURL: URL,
    name: String
  ) async throws {
    let first = try temporaryFile(
      named: name, contents: Data("duplicate first \(UUID().uuidString)".utf8))
    let other = try temporaryFile(
      named: "other-\(UUID().uuidString.prefix(8)).txt",
      contents: Data("duplicate second \(UUID().uuidString)".utf8))
    defer {
      try? FileManager.default.removeItem(at: first.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: other.deletingLastPathComponent())
    }
    try cli.run(["add", runPath, first.path])
    try cli.run(["add", runPath, other.path])
    try await app.forceReload(account: email)
    let firstRow = try await waitForRow(app, account: email, path: "\(runPath)/\(name)")
    let secondRow = try await waitForRow(
      app, account: email, path: "\(runPath)/\(other.lastPathComponent)")
    try cli.run(["rename", "\(runPath)/\(other.lastPathComponent)", name])
    try await app.forceReload(account: email)
    let rows = [firstRow, secondRow]

    let byIdentifier = try await waitForBothRows(
      app, at: runURL, identifiers: rows.map(\.identifier), timeout: 180)
    #expect(
      byIdentifier[firstRow.identifier] != nil && byIdentifier[secondRow.identifier] != nil,
      "Finder did not show both files of the exact-name pair")
    print(
      "CONF-11 exact name: store names \(rows.map(\.name)); Finder names \(byIdentifier.mapValues(\.item.filename))"
    )

    guard
      let bounced = rows.first(where: { row in
        guard let entry = byIdentifier[row.identifier] else { return false }
        return entry.item.filename != name
      })
    else {
      print("CONF-11 exact name: fileproviderd renamed neither item")
      return
    }
    let observed = try #require(byIdentifier[bounced.identifier]?.item.filename)
    let settled = try await waitForRow(
      app, account: email, identifier: bounced.identifier
    ) { $0.name == observed }
    #expect(settled.handle == bounced.handle, "the system's rename changed the handle")
    let untouched = try #require(rows.first { $0.identifier != bounced.identifier })
    let stillThere = try await waitForRow(
      app, account: email, identifier: untouched.identifier)
    #expect(stillThere.name == untouched.name)
    #expect(stillThere.handle == untouched.handle)

    let listed = try cli.run(["list", runPath])
    #expect(listed.contains("name=\(observed)"), "the system's rename never reached MEGA")
    let versions = try cli.run(["versions", "\(runPath)/\(observed)"])
    #expect(versionCount(versions) == 1, "the system's rename made a Version")
    try await Task.sleep(for: .seconds(5))
    let stable = try await waitForRow(
      app, account: email, identifier: bounced.identifier)
    #expect(stable.name == observed, "a rename loop followed")
    print(
      "CONF-11 exact name: fileproviderd renamed one of two \(name) to \(observed); MEGA holds both"
    )
  }

  private func driveURL(_ drive: URL, _ path: String) -> URL {
    var url = drive
    for component in path.split(separator: "/", omittingEmptySubsequences: true) {
      url.appendPathComponent(String(component))
    }
    return url
  }

  private func temporaryFile(named name: String, contents: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-names-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url)
    return url
  }

  /// A fileproviderd path that is not in one of its `FPFS` names is hidden from
  /// Finder. Every live run's run folder starts with the runner's `marker`.
  private func listedNames(at folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
      .filter { !$0.hasPrefix(".") && $0 != "marker" }
      .sorted()
  }

  /// Waits for the system's bounce to settle: it can rename the Mac's file or
  /// MEGA's item, and only one of them carries the new name.
  private struct BounceSettlement {
    let row: DebugRow
    let megaName: String
    let renamedProviderItem: Bool
  }

  private func waitForBounceSettled(  // swiftlint:disable:this function_parameter_count
    _ app: LiveApp,
    account: String,
    runPath: String,
    name: String,
    bounced: String,
    megaIdentifier: String,
    timeout: TimeInterval
  ) async throws -> BounceSettlement {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let provider = try? app.readRow(account: account, identifier: megaIdentifier)
      if provider?.name == bounced,
        let mac = try? app.row(account: account, path: "\(runPath)/\(name)")
      {
        return BounceSettlement(row: mac, megaName: bounced, renamedProviderItem: true)
      }
      if let other = try? app.row(account: account, path: "\(runPath)/\(bounced)"),
        other.identifier != megaIdentifier
      {
        return BounceSettlement(row: other, megaName: name, renamedProviderItem: false)
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "neither \(name) nor \(bounced) settled after the system's bounce")
  }

  private func waitForRow(
    _ app: LiveApp,
    account: String,
    path: String,
    timeout: TimeInterval = 120,
    where predicate: (DebugRow) -> Bool = { _ in true }
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try app.row(account: account, path: path), predicate(row) {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the store never held a row at \(path)")
  }

  private func waitForRow(
    _ app: LiveApp,
    account: String,
    identifier: String,
    timeout: TimeInterval = 120,
    where predicate: (DebugRow) -> Bool = { _ in true }
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let row = try? app.readRow(account: account, identifier: identifier),
        predicate(row)
      {
        return row
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the store never held the row \(identifier)")
  }

  /// The name spellings MEGA's SDK may send: as written, NFC and NFD.
  private func spellings(of name: String) -> [String] {
    var names = [name]
    for spelling in [
      name.precomposedStringWithCanonicalMapping,
      name.decomposedStringWithCanonicalMapping,
    ] where !names.contains(spelling) {
      names.append(spelling)
    }
    return names
  }

  private func waitForRow(
    _ app: LiveApp,
    account: String,
    anyOf paths: [String],
    timeout: TimeInterval = 120
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      for path in paths {
        if let row = try? app.row(account: account, path: path) {
          return row
        }
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the store never held a row at any of \(paths)")
  }

  private func waitForVisibleItem(
    _ app: LiveApp,
    url: URL,
    name: String,
    timeout: TimeInterval
  ) async throws -> EvaluatedItem {
    try await waitForVisiblePath(url, timeout: timeout)
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let item = try? app.evaluate(path: url), item.filename == name {
        return item
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("Finder never showed \(url.path) as \(name)")
  }

  /// Waits for the system to rename the Mac's file away from the name MEGA
  /// holds, and returns the name it chose.
  private func waitForBouncedName(
    at folder: URL,
    taken: String,
    timeout: TimeInterval
  ) async throws -> String {
    let deadline = Date().addingTimeInterval(timeout)
    var last: [String] = []
    while Date() < deadline {
      last = listedNames(at: folder)
      if let name = last.first(where: { $0 != taken }) {
        return name
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected(
      "fileproviderd never renamed the Mac's \(taken); the folder held \(last)")
  }

  /// Both rows as fileproviderd shows them, keyed by the store identifier.
  /// Their names can differ from MEGA's when the system bounces one.
  private func waitForBothRows(
    _ app: LiveApp,
    at folder: URL,
    identifiers: [String],
    timeout: TimeInterval
  ) async throws -> [String: (name: String, item: EvaluatedItem)] {
    let deadline = Date().addingTimeInterval(timeout)
    var last: [String] = []
    while Date() < deadline {
      last = listedNames(at: folder)
      var found: [String: (name: String, item: EvaluatedItem)] = [:]
      for candidate in last {
        if let item = try? app.evaluate(path: folder.appendingPathComponent(candidate)),
          let identifier = item.identifier
        {
          found[identifier] = (candidate, item)
        }
      }
      if identifiers.allSatisfy({ found[$0] != nil }) {
        return found
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected(
      "Finder never showed \(identifiers.joined(separator: ", ")); the folder held \(last)")
  }

  private func versionCount(_ output: String) -> Int {
    output.components(separatedBy: "VERSION").count - 1
  }
}
