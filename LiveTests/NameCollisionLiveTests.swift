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
      // The system replicates a folder's children lazily: it fetches the list
      // on first access by calling the folder's enumerator
      // (`NSFileProviderReplicatedExtension.h:205-208`). Reading the folder
      // before the local write makes that materialization happen while the
      // working-set signal is held, so the write reaches `createItem` instead of
      // an enumeration that would learn about MEGA's file first.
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

      // The system bounces the Mac's file to a free name and retries the create
      // with that name. MEGA's item must keep its own name and handle.
      let bounced = try await waitForBouncedName(
        at: runURL, taken: name, timeout: 180)
      try app.releaseWorkingSetSignal(account: email)
      released = true

      let bouncedRow = try await waitForRow(
        app, account: email, path: "\(runPath)/\(bounced)")
      #expect(bouncedRow.handle != megaRow.handle, "the Mac's file became a Version of MEGA's")
      #expect(bouncedRow.size == Int64(macBytes.count))
      #expect(bouncedRow.name == bounced, "the retry moved the Mac's file off the bounced name")
      let megaRowAfter = try await waitForRow(
        app, account: email, path: "\(runPath)/\(name)")
      #expect(megaRowAfter.identifier == megaRow.identifier)
      #expect(megaRowAfter.handle == megaRow.handle)
      #expect(megaRowAfter.name == name, "the retry renamed MEGA's item")
      _ = try await waitForVisibleItem(
        app, url: runURL.appendingPathComponent(name), name: name, timeout: 120)
      _ = try await waitForVisibleItem(
        app, url: runURL.appendingPathComponent(bounced), name: bounced, timeout: 120)

      let listed = try cli.run(["list", runPath])
      #expect(listed.contains("name=\(name)"), "MEGA lost its file")
      #expect(listed.contains("name=\(bounced)"), "MEGA does not hold the bounced file")
      let originalVersions = try cli.run(["versions", "\(runPath)/\(name)"])
      #expect(versionCount(originalVersions) == 1, "MEGA's file gained a Version")
      let bouncedVersions = try cli.run(["versions", "\(runPath)/\(bounced)"])
      #expect(versionCount(bouncedVersions) == 1, "the Mac's file gained a Version")
      let original = try await mega.node(megaHandle)
      #expect(original.name == name, "MEGA's item lost its name")
      #expect(original.parent == run.handle)
      #expect(original.size == Int64(megaBytes.count))
      print(
        "CONF-10: the system bounced the Mac's file to \(bounced); MEGA keeps \(name) and \(original.handle.hex), one Version each"
      )
    }
  }

  @Test(
    "CONF-11: names that clash only on the Mac both show, MEGA keeps both names, and the Mac's name stays local",
    .scenario("CONF-11")
  )
  func namesThatClashOnlyOnTheMac() async throws {
    try await withLiveApp { app, email, run, mega in
      let cli = try MegaCLI(service: LiveConfig.load().accountService)
      let drive = try app.driveFolder(for: email)
      let runPath = "/Kumo tests/\(run.name)"
      _ = try await waitForRow(app, account: email, path: runPath)
      let runURL = driveURL(drive, runPath)
      let suffix = UUID().uuidString.prefix(8)
      // An edit makes a Version only when versioning is on (UPLOAD-11).
      let wasOn = try await mega.fileVersioning()
      if !wasOn { try await mega.setFileVersioning(true) }
      do {
        try await checkControlEdit(
          app, cli: cli, email: email, runPath: runPath)
        try await checkPairs(
          app, cli: cli, email: email, runPath: runPath, runURL: runURL, suffix: suffix)
      } catch {
        if !wasOn { try? await mega.setFileVersioning(false) }
        throw error
      }
      if !wasOn { try await mega.setFileVersioning(false) }
    }
  }

  private func checkPairs(  // swiftlint:disable:this function_parameter_count
    _ app: LiveApp,
    cli: MegaCLI,
    email: String,
    runPath: String,
    runURL: URL,
    suffix: some StringProtocol
  ) async throws {
    // A pair that throws is recorded, and the other pairs still run.
    do {
      try await checkPair(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        pair: NamePair(label: "case", first: "Case-\(suffix).txt", second: "case-\(suffix).txt")
      )
    } catch {
      Issue.record("the case pair stopped before its last check: \(error)")
    }
    do {
      try await checkPair(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        pair: NamePair(
          label: "normalization", first: "cafe\u{0301}-\(suffix).txt",
          second: "café-\(suffix).txt", secondByRename: true)
      )
    } catch {
      Issue.record("the normalization pair stopped before its last check: \(error)")
    }
    do {
      try await checkPair(
        app, cli: cli, email: email, runPath: runPath, runURL: runURL,
        pair: NamePair(
          label: "exact name", first: "duplicate-\(suffix).txt",
          second: "duplicate-\(suffix).txt", secondByRename: true)
      )
    } catch {
      Issue.record("the exact name pair stopped before its last check: \(error)")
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

/// Two MEGA names that clash on the Mac, with the label the checks print.
private struct NamePair {
  let label: String
  let first: String
  let second: String
  var secondByRename = false
}

extension NameCollisionLiveTests {
  // A pair of MEGA names that clash on the Mac. MEGA keeps both names and
  // handles. fileproviderd gives one item a local name, which stays on the Mac:
  // `NSFileProviderManager.h:110-116` says such names are not synced up to the
  // provider, and ADR-0005 keeps that rule. Names are compared as bytes, because
  // Swift's `==` treats NFC and NFD spellings as equal.
  // swiftlint:disable:next function_body_length function_parameter_count
  private func checkPair(
    _ app: LiveApp,
    cli: MegaCLI,
    email: String,
    runPath: String,
    runURL: URL,
    pair: NamePair
  ) async throws {
    let label = pair.label
    let first = pair.first
    let second = pair.second
    let secondByRename = pair.secondByRename
    let firstSource = try temporaryFile(
      named: first, contents: Data("\(label) first \(UUID().uuidString)".utf8))
    // An upload under the second spelling would become a Version, because the
    // SDK's `getovnode` folds names. A rename sends the name without that lookup.
    let secondAdded = secondByRename ? "temporary-\(UUID().uuidString.prefix(8)).txt" : second
    let secondSource = try temporaryFile(
      named: secondAdded, contents: Data("\(label) second \(UUID().uuidString)".utf8))
    defer {
      try? FileManager.default.removeItem(at: firstSource.deletingLastPathComponent())
      try? FileManager.default.removeItem(at: secondSource.deletingLastPathComponent())
    }
    _ = try cli.run(["add", runPath, firstSource.path])
    let firstRow = try await waitForRow(
      app, account: email, anyOf: spellings(of: first).map { "\(runPath)/\($0)" })
    _ = try cli.run(["add", runPath, secondSource.path])
    let added = try await waitForRow(app, account: email, path: "\(runPath)/\(secondAdded)")
    if secondByRename {
      _ = try cli.run(["rename", "\(runPath)/\(secondAdded)", second])
    }
    let secondRow = try await waitForRow(
      app, account: email, identifier: added.identifier
    ) { bytesEqual($0.name, second) }
    let rows = [firstRow, secondRow]

    _ = try await waitForBothRows(
      app, at: runURL, identifiers: rows.map(\.identifier), timeout: 180)
    // The system can bounce one item a moment after both show, so wait until one
    // of them differs from its MEGA name. Then wait for the on-disk names to hold
    // still: a MEGA rename reaches the Mac after its row, so a snapshot taken in
    // between names the item by its old name.
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline, localRows(rows, diskNames(app, at: runURL)).isEmpty {
      try await Task.sleep(for: .milliseconds(500))
    }
    let onDisk = try await settledDiskNames(app, at: runURL)
    print("CONF-11 \(label): MEGA names \(rows.map(\.name)); on-disk names \(onDisk)")
    let local = localRows(rows, onDisk)
    #expect(
      local.count == 1,
      "the \(label) pair should show one item under a local name; on disk \(onDisk), MEGA \(rows.map(\.name))"
    )
    guard
      let localRow = local.first,
      let localName = onDisk[localRow.identifier],
      let remoteRow = rows.first(where: { $0.identifier != localRow.identifier })
    else {
      return
    }

    // MEGA keeps both names and handles, checked by bytes.
    let nodes = megaNodes(in: try cli.run(["list", runPath]))
    for row in rows {
      #expect(
        nodes.contains { bytesEqual($0.name, row.name) && $0.handle == row.handle },
        "MEGA does not hold \(row.name) with handle \(row.handle), \(label) pair")
    }

    // Nothing changes after a wait: the store keeps MEGA's names, and the
    // on-disk names stay where they were.
    try await Task.sleep(for: .seconds(5))
    for row in rows {
      do {
        let now = try await waitForRow(app, account: email, identifier: row.identifier)
        #expect(bytesEqual(now.name, row.name), "the store renamed \(row.name) to \(now.name)")
        #expect(now.handle == row.handle, "the store changed \(row.name)'s handle")
      } catch {
        Issue.record("the \(label) pair: the store no longer answers for \(row.name): \(error)")
      }
    }
    #expect(
      sameNames(diskNames(app, at: runURL), onDisk, for: rows.map(\.identifier)),
      "the on-disk names changed after a wait, \(label) pair")

    // A Finder rename of the local name reaches the store and MEGA, with the
    // same identifier and handle. It runs before the edits, so a failed edit
    // cannot hide it, and the other item must stay untouched.
    let renamed = try await checkFinderRename(
      app, cli: cli, account: email, runPath: runPath,
      local: localRow, localName: localName, other: remoteRow)

    // An edit to either file makes a Version of that file alone. The system
    // writes an edit through a coordinated write that waits for the item's
    // contents. A write that fails is recorded here, and the pair's last check
    // still runs.
    var remoteNow = remoteRow
    do {
      remoteNow = try await checkEdit(
        app, cli: cli, account: email, runPath: runPath,
        edited: remoteRow, diskName: remoteRow.name, other: renamed)
    } catch {
      Issue.record("the \(label) pair: the edit of MEGA's \(remoteRow.name) failed: \(error)")
    }
    var localNow = renamed
    do {
      localNow = try await checkEdit(
        app, cli: cli, account: email, runPath: runPath,
        edited: renamed, diskName: renamed.name, other: remoteNow)
    } catch {
      Issue.record("the \(label) pair: the edit of the local \(renamed.name) failed: \(error)")
    }
    // A second save of the same MEGA file is an ordinary Version: a file the first
    // save renamed keeps the name it got (CONF-15).
    do {
      // The local item was saved after the first save, so the second save checks
      // it as it stands, and the file has a third Version.
      let again = try await checkEdit(
        app, cli: cli, account: email, runPath: runPath,
        edited: remoteNow, diskName: remoteNow.name, other: localNow, versions: 3)
      #expect(
        again.name == remoteNow.name,
        "the second save of \(remoteNow.name) renamed it to \(again.name)")
    } catch {
      Issue.record("the \(label) pair: the second save of \(remoteNow.name) failed: \(error)")
    }
    print("CONF-11 \(label): checks finished for MEGA \(rows.map(\.name))")
  }

  /// Opens a Placeholder the way Finder does before an edit: a coordinated read
  /// asks the system for the contents, and the item must then report
  /// `isDownloaded`. A write to a Placeholder whose contents have not arrived
  /// fails with NSCocoaErrorDomain 512 once the system's coordination gives up,
  /// about 40 seconds on, and the fetch can take longer than that under MEGA's
  /// request retries (live run 2026-11-06T20-28-04Z-live).
  private func materialize(
    _ app: LiveApp,
    account: String,
    runPath: String,
    name: String,
    timeout: TimeInterval = 240
  ) async throws {
    let drive = try app.driveFolder(for: account)
    let url = driveURL(drive, "\(runPath)/\(name)")
    try await Task.detached {
      var coordinationError: NSError?
      var readError: Error?
      NSFileCoordinator().coordinate(
        readingItemAt: url, options: [], error: &coordinationError
      ) { readable in
        do {
          _ = try Data(contentsOf: readable)
        } catch {
          readError = error
        }
      }
      if let coordinationError { throw coordinationError }
      if let readError { throw readError }
    }.value
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if try app.evaluate(path: url).fields["isDownloaded"] == "1" {
        return
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected("the contents of \(name) never reached the Mac")
  }

  /// A MEGA file no name clashes with, written through the same `placeItem` as
  /// the pairs' edits. A failure here means the write fails without a clash.
  private func checkControlEdit(
    _ app: LiveApp,
    cli: MegaCLI,
    email: String,
    runPath: String
  ) async throws {
    let name = "control-\(UUID().uuidString.prefix(8)).txt"
    let source = try temporaryFile(named: name, contents: Data("control first".utf8))
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    _ = try cli.run(["add", runPath, source.path])
    let row = try await waitForRow(app, account: email, path: "\(runPath)/\(name)")
    let edit = try app.placeSource(Data("control second \(UUID().uuidString)".utf8), name: name)
    defer { try? FileManager.default.removeItem(at: edit.deletingLastPathComponent()) }
    try await materialize(app, account: email, runPath: runPath, name: name)
    do {
      try app.placeItem(
        account: email, path: "\(runPath)/\(name)", source: edit, kind: "file")
    } catch {
      Issue.record("the control edit of a non-clashing Placeholder failed: \(error)")
      return
    }
    let after = try await waitForRow(app, account: email, identifier: row.identifier) {
      $0.handle != row.handle
    }
    let versions = versionCount(try cli.run(["versions", "\(runPath)/\(name)"]))
    #expect(versions == 2, "the control edit did not make a Version")
    print("CONF-11 control: \(name) took handle \(after.handle) over \(row.handle)")
  }

  /// The items whose on-disk name differs from the MEGA name the store holds.
  /// The items the Mac shows under a name other than MEGA's. The Mac treats NFC
  /// and NFD spellings as one name, so this compares the way Swift's `==` does,
  /// and a spelling the Mac only normalizes is not a local name.
  private func localRows(_ rows: [DebugRow], _ onDisk: [String: String]) -> [DebugRow] {
    rows.filter { row in
      onDisk[row.identifier].map { $0 != row.name } ?? false
    }
  }

  /// The on-disk name of each item in the Drive folder, keyed by identifier.
  private func diskNames(_ app: LiveApp, at folder: URL) -> [String: String] {
    var found: [String: String] = [:]
    for candidate in listedNames(at: folder) {
      if let item = try? app.evaluate(path: folder.appendingPathComponent(candidate)),
        let identifier = item.identifier
      {
        found[identifier] = candidate
      }
    }
    return found
  }

  /// The on-disk names once they have held still for three seconds, or the last
  /// read after 90 seconds. A snapshot taken while a rename is landing would name
  /// an item by its old name.
  private func settledDiskNames(_ app: LiveApp, at folder: URL) async throws -> [String: String] {
    let deadline = Date().addingTimeInterval(90)
    var previous = diskNames(app, at: folder)
    var stableSince = Date()
    while Date() < deadline, Date().timeIntervalSince(stableSince) < 3 {
      try await Task.sleep(for: .milliseconds(500))
      let current = diskNames(app, at: folder)
      if !sameDiskNames(current, previous) {
        stableSince = Date()
      }
      previous = current
    }
    return previous
  }

  /// Whether two maps of on-disk names hold the same identifiers with the same
  /// names, byte for byte.
  private func sameDiskNames(_ lhs: [String: String], _ rhs: [String: String]) -> Bool {
    lhs.count == rhs.count
      && lhs.allSatisfy { identifier, name in
        rhs[identifier].map { bytesEqual($0, name) } ?? false
      }
  }

  /// Whether the two maps hold the same on-disk name, byte for byte, for each of
  /// `identifiers`.
  private func sameNames(
    _ lhs: [String: String],
    _ rhs: [String: String],
    for identifiers: [String]
  ) -> Bool {
    identifiers.allSatisfy { identifier in
      guard let left = lhs[identifier], let right = rhs[identifier] else { return false }
      return bytesEqual(left, right)
    }
  }

  private func bytesEqual(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
  }

  /// The nodes `kumo-mega list` printed, each with its handle without `0x` and
  /// its name as written.
  private func megaNodes(in listing: String) -> [(handle: String, name: String)] {
    listing.split(separator: "\n").compactMap { line in
      guard
        let handleStart = line.range(of: "handle=0x", options: .literal),
        let nameStart = line.range(of: " name=", options: .literal)
      else {
        return nil
      }
      let handle = line[handleStart.upperBound...].prefix { $0 != " " }
      return (String(handle), String(line[nameStart.upperBound...]))
    }
  }

  /// Edits one item on disk and checks that the edit made a Version of that
  /// item alone: the other item keeps its handle and its Version count.
  private func checkEdit(  // swiftlint:disable:this function_parameter_count
    _ app: LiveApp,
    cli: MegaCLI,
    account: String,
    runPath: String,
    edited: DebugRow,
    diskName: String,
    other: DebugRow,
    versions: Int = 2
  ) async throws -> DebugRow {
    let otherVersions = versionCount(try cli.run(["versions", "\(runPath)/\(other.name)"]))
    let contents = Data("edited \(UUID().uuidString)".utf8)
    let source = try app.placeSource(contents, name: diskName)
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    try await materialize(app, account: account, runPath: runPath, name: diskName)
    try app.placeItem(
      account: account, path: "\(runPath)/\(diskName)", source: source, kind: "file")
    let after = try await waitForRow(app, account: account, identifier: edited.identifier) {
      $0.handle != edited.handle
    }
    let editedVersions = versionCount(try cli.run(["versions", "\(runPath)/\(edited.name)"]))
    if editedVersions != versions {
      // On a failed count, the folder as MEGA holds it, for the run's record.
      print("CONF-11 edit: MEGA folder after the save: \(try cli.run(["list", runPath]))")
    }
    #expect(
      editedVersions == versions,
      "the edit of \(edited.name) left \(editedVersions) Versions, not \(versions)")
    let otherNow = try app.readRow(account: account, identifier: other.identifier)
    #expect(otherNow.handle == other.handle, "the edit of \(edited.name) changed \(other.name)")
    let otherVersionsNow = versionCount(try cli.run(["versions", "\(runPath)/\(other.name)"]))
    #expect(
      otherVersionsNow == otherVersions,
      "the edit of \(edited.name) added a Version of \(other.name)")
    return after
  }

  /// Renames the local item in Finder and checks that the store and MEGA take
  /// the new name with the same identifier and handle.
  private func checkFinderRename(  // swiftlint:disable:this function_parameter_count
    _ app: LiveApp,
    cli: MegaCLI,
    account: String,
    runPath: String,
    local: DebugRow,
    localName: String,
    other: DebugRow
  ) async throws -> DebugRow {
    let finderName = "finder-\(UUID().uuidString.prefix(6)).txt"
    try app.changeItem(
      account: account,
      operation: "rename",
      path: "\(runPath)/\(localName)",
      destination: finderName
    )
    let renamed = try await waitForRow(app, account: account, identifier: local.identifier) {
      bytesEqual($0.name, finderName)
    }
    #expect(renamed.handle == local.handle, "the Finder rename changed the handle")
    let nodes = megaNodes(in: try cli.run(["list", runPath]))
    #expect(
      nodes.contains { bytesEqual($0.name, finderName) && $0.handle == local.handle },
      "the Finder rename never reached MEGA")
    let otherNow = try app.readRow(account: account, identifier: other.identifier)
    #expect(
      bytesEqual(otherNow.name, other.name) && otherNow.handle == other.handle,
      "the Finder rename changed \(other.name)")
    return renamed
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

  /// The name spellings MEGA's SDK may send: as written, NFC and NFD. The
  /// duplicates are compared as bytes: Swift's `==` calls NFC and NFD equal.
  private func spellings(of name: String) -> [String] {
    var names = [name]
    for spelling in [
      name.precomposedStringWithCanonicalMapping,
      name.decomposedStringWithCanonicalMapping,
    ] where !names.contains(where: { $0.utf8.elementsEqual(spelling.utf8) }) {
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
        if let row = try app.row(account: account, path: path) {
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
