import AppKit
import Foundation
import KumoLogic

enum LiveFailure: Error, CustomStringConvertible {
  case appMissing(String)
  case appGroupMissing(String)
  case appDidNotStart(String)
  case driveTurnedOff([String])
  case unexpected(String)
  case unanswered(String)
  case commandFailed(String)

  var description: String {
    switch self {
    case .appMissing(let path):
      return "Kumo Dev is not installed at \(path); run `mise run live-tests`"
    case .appGroupMissing(let group):
      return "Kumo Dev's app group \(group) has no container"
    case .appDidNotStart(let reason):
      return "Kumo Dev did not answer its debug socket: \(reason)"
    case .driveTurnedOff(let lines):
      return (["A Kumo Dev Drive is turned off. Click Enable in its Finder window."] + lines)
        .joined(separator: "\n")
    case .unexpected(let reason):
      return reason
    case .unanswered(let reason):
      return "waiting until stable failed: \(reason)"
    case .commandFailed(let reason):
      return reason
    }
  }
}

/// One installed Kumo Dev, launched normally and driven through its debug
/// socket. The runner never passes launch arguments; every command is typed.
final class LiveApp {
  static let bundleIdentifier = "dev.ranokay.kumo.dev"

  let config: LiveConfig
  let appURL: URL
  let socketURL: URL
  let token: String
  let tokenURL: URL
  let appGroup: String
  let containerURL: URL

  private var process: Process?
  private var drives: [DebugDriveState] = []
  private let logHandle: FileHandle?

  init(config: LiveConfig) throws {
    self.config = config
    let home = FileManager.default.homeDirectoryForCurrentUser
    appURL = home.appendingPathComponent("Applications/Kumo Dev/Kumo.app", isDirectory: true)
    guard FileManager.default.fileExists(atPath: appURL.path) else {
      throw LiveFailure.appMissing(appURL.path)
    }
    guard let bundle = Bundle(url: appURL),
      let group = bundle.object(forInfoDictionaryKey: "KumoAppGroup") as? String
    else {
      throw LiveFailure.appGroupMissing("Info.plist")
    }
    appGroup = group
    guard
      let container = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: group
      )
    else {
      throw LiveFailure.appGroupMissing(group)
    }
    containerURL = container
    let variant = Variant(
      appBundleID: LiveApp.bundleIdentifier,
      appGroup: group,
      containerURL: container
    )
    socketURL = variant.debugSocketURL
    token = DebugToken.make()
    tokenURL = variant.debugTokenURL

    try FileManager.default.createDirectory(
      at: config.resultsURL,
      withIntermediateDirectories: true
    )
    let logURL = config.resultsURL.appendingPathComponent("kumo-dev.log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    logHandle = try FileHandle(forWritingTo: logURL)
  }

  deinit {
    try? logHandle?.close()
    try? FileManager.default.removeItem(at: tokenURL)
  }

  func launch() throws {
    terminateRunningCopies()
    try DebugToken.write(token, to: tokenURL)
    // The extension can start a copy of its own while this one starts, and a
    // copy from another path would answer the shared socket with another
    // build's state. Keep exactly one copy, from this build.
    for attempt in 0..<2 {
      try start()
      try waitForDebugSocket()
      if isSoleInstalledCopy() {
        return
      }
      print("live found another Kumo Dev copy beside the installed one")
      if attempt == 0 {
        terminateRunningCopies()
      }
    }
    throw LiveFailure.appDidNotStart("more than one Kumo Dev answered the socket")
  }

  func waitForDebugSocket(timeout: TimeInterval = 60) throws {
    let deadline = Date().addingTimeInterval(timeout)
    var last: String?
    while Date() < deadline {
      do {
        let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 5)
          .send(.driveStates(id: UUID()))
        if case .driveStates(_, let drives) = answer {
          self.drives = drives
          // The extension starts Kumo at most once a minute. OPEN-2 quits this
          // app on purpose and expects the extension to start it again, so the
          // launch stamp the extension wrote before this app was up must not
          // count against that deliberate cold start.
          try? FileManager.default.removeItem(
            at: containerURL.appendingPathComponent("AppLaunch.json"))
          return
        }
        last = "unexpected answer \(answer)"
      } catch {
        last = String(describing: error)
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    throw LiveFailure.appDidNotStart(last ?? "no socket")
  }

  /// Every Kumo Dev Drive must be on before any scenario work. `kumo-debug` is
  /// added at launch, so wait for it before judging the list.
  func checkDrives() throws {
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
      let states = try driveStates()
      if states.contains(where: { $0.identifier == KumoDev.driveIdentifier }) {
        try requireAllOn(states)
        return
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    throw LiveFailure.unexpected("Kumo Dev never added its debug Drive")
  }

  func requireAllOn(_ states: [DebugDriveState]) throws {
    drives = states
    let off = states.filter { !$0.userEnabled }
    guard off.isEmpty else {
      throw LiveFailure.driveTurnedOff(
        off.map { drive in
          let folder = drive.finderPath ?? "~/Library/CloudStorage/Kumo-\(drive.displayName)"
          return "  \(drive.displayName): \(folder)"
        }
      )
    }
  }

  @discardableResult
  func signIn(service: String) throws -> (email: String, path: DebugSignInPath) {
    let account = try TestAccountKeychain.read(service: service)
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 900).send(
      .signIn(id: UUID(), email: account.email, password: account.password)
    )
    switch answer {
    case .signedIn(_, let email, let path):
      print("live sign-in: \(path.rawValue) \(email)")
      return (email, path)
    case .failure(_, let reason):
      throw LiveFailure.unexpected("sign-in failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected sign-in answer \(answer)")
    }
  }

  /// Whether a Kumo Dev answers this run's token. A test may have quit it,
  /// and the extension may have started another since.
  func answers() -> Bool {
    (try? driveStates()) != nil
  }

  func driveStates() throws -> [DebugDriveState] {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 10)
      .send(.driveStates(id: UUID()))
    guard case .driveStates(_, let drives) = answer else {
      throw LiveFailure.unexpected("unexpected drive-states answer \(answer)")
    }
    return drives
  }

  /// The Account's Drive folder, from the app's user-visible URL.
  func driveFolder(for email: String) throws -> URL {
    let states = try driveStates()
    try requireAllOn(states)
    guard
      let state = states.first(where: { $0.displayName == email }),
      let path = state.finderPath
    else {
      throw LiveFailure.unexpected("no Drive folder for \(email)")
    }
    return URL(fileURLWithPath: path, isDirectory: true)
  }

  func waitUntilStable(account: String, timeout: TimeInterval) throws -> TimeInterval {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: timeout + 60).send(
      .waitUntilStable(id: UUID(), account: account, timeout: timeout)
    )
    switch answer {
    case .stable(_, let elapsed):
      print("live waitForStabilization: answered in \(elapsed)s")
      return elapsed
    case .failure(_, let reason):
      if AccountEngine.StabilityError.isSystemWaitTimeout(reason) {
        throw LiveFailure.unanswered(reason)
      }
      throw LiveFailure.unexpected("waiting until stable failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected stable answer \(answer)")
    }
  }

  /// Finder's Remove Download, through the app that owns the Drive.
  func evict(account: String, path: String) throws {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 60).send(
      .evictItem(id: UUID(), account: account, path: path)
    )
    guard case .evicted = answer else {
      throw LiveFailure.unexpected("unexpected evict answer \(answer)")
    }
    print("live evicted: \(path)")
  }

  func readRow(account: String, path: String) throws -> DebugRow {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .readRow(id: UUID(), account: account, path: path)
    )
    switch answer {
    case .row(_, let row):
      return row
    case .failure(_, let reason):
      throw LiveFailure.unexpected("read row failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected row answer \(answer)")
    }
  }

  /// The uploads the Account is running, including the bytes a resumed
  /// transfer started from.
  func uploadStates(account: String) throws -> [DebugUpload] {
    let answer = try sendDebug(.uploadStates(id: UUID(), account: account), timeout: 30)
    guard case .uploads(_, let uploads) = answer else {
      throw LiveFailure.unexpected("unexpected upload-states answer \(answer)")
    }
    return uploads
  }

  /// Caps the SDK's upload speed. UPLOAD-4 and UPLOAD-18 use it to keep a
  /// transfer slow enough to observe.
  func setUploadSpeed(account: String, bytesPerSecond: Int64) throws {
    let answer = try sendDebug(
      .setUploadSpeed(id: UUID(), account: account, bytesPerSecond: bytesPerSecond),
      timeout: 30
    )
    guard case .uploadSpeedSet(_, let applied) = answer else {
      throw LiveFailure.unexpected("unexpected upload-speed answer \(answer)")
    }
    guard applied else {
      throw LiveFailure.unexpected("the SDK refused the upload speed limit")
    }
    print("live set upload speed to \(bytesPerSecond) bytes/s")
  }

  /// Quits the installed Kumo Dev through its own Quit path and waits for it to
  /// exit. It never launches it again: the extension must do that.
  func terminateForRestart(oldPID: pid_t?) throws {
    let quitAt = Date()
    do {
      let answer = try sendDebug(.quit(id: UUID()), timeout: 30)
      print("live quit answer: \(answer)")
    } catch {
      print("live quit send failed: \(error)")
    }
    let deadline = Date().addingTimeInterval(20)
    while runningPID() == oldPID, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.1)
    }
    guard runningPID() != oldPID else {
      throw LiveFailure.unexpected("Kumo Dev did not quit normally")
    }
    // A crash ends the process as a quit does. ReportCrash writes the report a
    // moment after the exit, so wait for one before calling the quit clean.
    let reportDeadline = Date().addingTimeInterval(5)
    while Date() < reportDeadline {
      if let report = Self.crashReports(since: quitAt).first {
        throw LiveFailure.unexpected(
          "Kumo Dev crashed while quitting: \(report.lastPathComponent)")
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    print("live quit Kumo Dev and waited for the extension to start it")
  }

  /// Kumo Dev's crash reports written since `date`, told from the user's Kumo
  /// by the bundle ID on the report's first line.
  static func crashReports(since date: Date) -> [URL] {
    let folder = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Logs/DiagnosticReports")
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
    return files.filter { url in
      guard url.pathExtension == "ips",
        let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
        created >= date,
        let text = try? String(contentsOf: url, encoding: .utf8),
        let header = text.split(separator: "\n", maxSplits: 1).first
      else { return false }
      return header.contains("\"bundleID\":\"\(bundleIdentifier)\"")
    }
  }

  /// The PID of the running Kumo Dev, or nil when none answers.
  func runningPID() -> pid_t? {
    NSRunningApplication.runningApplications(withBundleIdentifier: LiveApp.bundleIdentifier)
      .first?.processIdentifier
  }

  /// Waits for a PID different from `previous`, without launching Kumo Dev.
  func waitForRelaunch(after previous: pid_t?, timeout: TimeInterval = 30) throws -> pid_t {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let pid = runningPID(), pid != previous, (try? driveStates()) != nil {
        return pid
      }
      Thread.sleep(forTimeInterval: 0.25)
    }
    throw LiveFailure.unexpected("the extension did not start Kumo Dev again")
  }

  /// Sends one typed debug request. The timeout covers the whole exchange, so
  /// a reload that reads a large Account gets its own.
  func sendDebug(_ request: DebugRequest, timeout: TimeInterval = 30) throws -> DebugAnswer {
    try DebugSocketClient(path: socketURL, token: token, timeout: timeout).send(request)
  }

  /// `fileproviderctl evaluate` on the item's path. The command is the
  /// unsandboxed runner's view of the same item fileproviderd sees.
  func evaluate(path: URL) throws -> EvaluatedItem {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/fileproviderctl")
    process.arguments = ["evaluate", path.path]
    let output = Pipe()
    let errors = Pipe()
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    let errorData = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(data: data, encoding: .utf8) ?? ""
    let errorText = String(data: errorData, encoding: .utf8) ?? ""
    try Data(text.utf8).write(
      to: config.resultsURL.appendingPathComponent("evaluate.txt"), options: .atomic)
    guard process.terminationStatus == 0 else {
      throw LiveFailure.commandFailed(
        "fileproviderctl evaluate failed for \(path.path): \(errorText.trimmingCharacters(in: .whitespacesAndNewlines))"
      )
    }
    return try EvaluatedItem(text: text)
  }

  func stop() {
    process?.terminate()
    let deadline = Date().addingTimeInterval(10)
    while process?.isRunning == true, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.1)
    }
    if process?.isRunning == true {
      process?.interrupt()
    }
    process = nil
    stopAllCopies()
    try? FileManager.default.removeItem(at: tokenURL)
  }

  /// Stops every Kumo Dev, including one the extension started after the test
  /// quit its own copy.
  func stopAllCopies() {
    terminateRunningCopies()
  }
}

extension LiveApp {
  /// Runs Kumo's wake/network catch-up for the Account, timeout included.
  func forceCatchUp(account: String) throws {
    let answer = try sendDebug(
      .forceCatchUp(id: UUID(), account: account),
      timeout: 60
    )
    guard case .caughtUp = answer else {
      throw LiveFailure.unexpected("unexpected catch-up answer \(answer)")
    }
    print("live forced a catch-up")
  }

  /// Forces the SDK to read the whole tree from the servers and reconcile the
  /// store. A real reload of a large Account can take a while.
  func forceReload(account: String) throws {
    let answer = try sendDebug(
      .forceReload(id: UUID(), account: account),
      timeout: 180
    )
    guard case .reloaded = answer else {
      throw LiveFailure.unexpected("unexpected reload answer \(answer)")
    }
    print("live forced a reload")
  }

  private func terminateRunningCopies() {
    for app in NSRunningApplication.runningApplications(
      withBundleIdentifier: LiveApp.bundleIdentifier
    ) {
      app.terminate()
    }
    waitForQuit(timeout: 10)
    // A copy busy in a resume or a transfer can ignore a graceful quit longer
    // than a scenario can wait, and OPEN-2 needs every copy gone before it
    // opens a file. Force only the ones that outlive the graceful window.
    let stubborn = NSRunningApplication.runningApplications(
      withBundleIdentifier: LiveApp.bundleIdentifier)
    for app in stubborn {
      app.forceTerminate()
    }
    if !stubborn.isEmpty {
      waitForQuit(timeout: 5)
    }
  }

  private func waitForQuit(timeout: TimeInterval) {
    let deadline = Date().addingTimeInterval(timeout)
    while !NSRunningApplication.runningApplications(withBundleIdentifier: LiveApp.bundleIdentifier)
      .isEmpty, Date() < deadline
    {
      Thread.sleep(forTimeInterval: 0.1)
    }
  }
}

extension LiveApp {
  private func start() throws {
    let executable = appURL.appendingPathComponent("Contents/MacOS/Kumo")
    guard FileManager.default.isExecutableFile(atPath: executable.path) else {
      throw LiveFailure.appMissing(executable.path)
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = []
    process.environment = ProcessInfo.processInfo.environment
    if let logHandle {
      process.standardOutput = logHandle
      process.standardError = logHandle
    }
    try process.run()
    self.process = process
  }

  /// One Kumo Dev is running and it is the installed build. A stale copy at
  /// another path, or a second copy, can answer the debug socket.
  func isSoleInstalledCopy() -> Bool {
    let copies = NSRunningApplication.runningApplications(
      withBundleIdentifier: Self.bundleIdentifier)
    guard copies.count == 1, let bundle = copies[0].bundleURL else {
      return false
    }
    return bundle.standardizedFileURL == appURL.standardizedFileURL
  }
}
