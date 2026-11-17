import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization
import Testing

public struct MegaCredentials: Sendable {
  public let email: String
  public let password: String

  public init(email: String, password: String) {
    self.email = email
    self.password = password
  }
}

/// What one run of the contract suite needs: the tree its scenarios read and a
/// way to make a fresh client. The fake shares one `FakeMegaServer`; the SDK
/// adapter gets a fresh cache directory in each closure.
public struct MegaContractContext: Sendable {
  public let fixture: MegaFixture
  public let credentials: MegaCredentials
  public let makeMega: @Sendable () async throws -> any MegaProtocol

  public init(
    fixture: MegaFixture,
    credentials: MegaCredentials,
    makeMega: @escaping @Sendable () async throws -> any MegaProtocol
  ) {
    self.fixture = fixture
    self.credentials = credentials
    self.makeMega = makeMega
  }
}

/// The one scenario suite, written once and run against the fake MEGA in the
/// logic layer and against the SDK adapter in the SDK layer.
public enum MegaContract {
  public static func resumedUploadsStartEmpty(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      #expect(mega.activeUploads().isEmpty)
      let stream = mega.resumedUploads()
      let first = await withTaskGroup(of: MegaUploadResumption?.self) { group in
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try? await Task.sleep(for: .milliseconds(50))
          return nil
        }
        let value = await group.next() ?? nil
        group.cancelAll()
        return value
      }
      #expect(first == nil, "a fresh client reported a resumed upload")
    }
  }

  /// MEGA-1: a wrong password is refused and mints no Session.
  public static func signInRefusesWrongPassword(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      await expectError(.invalidCredentials) {
        _ = try await mega.signIn(
          email: context.credentials.email,
          password: context.credentials.password + "-wrong"
        )
      }
      await expectError(.notSignedIn) {
        _ = try await mega.account()
      }
    }
  }

  /// MEGA-23: a two-factor Account refuses a sign-in without a code and a
  /// wrong code, and signs in with the right one; no Session exists until then.
  /// The fake runs this against its two-factor Account. Both MEGA test accounts
  /// have two-factor off, so the SDK suite has no row for this scenario
  /// (`docs/research/mega-two-factor.md`).
  public static func twoFactorSignIn(
    _ context: MegaContractContext,
    code: String,
    wrongCode: String
  ) async {
    await withMega(context) { mega in
      await expectError(.twoFactorRequired) {
        _ = try await mega.signIn(
          email: context.credentials.email,
          password: context.credentials.password
        )
      }
      await expectError(.notSignedIn) {
        _ = try await mega.account()
      }
      await expectError(.twoFactorCodeIncorrect) {
        _ = try await mega.signIn(
          email: context.credentials.email,
          password: context.credentials.password,
          code: wrongCode
        )
      }
      await expectError(.notSignedIn) {
        _ = try await mega.account()
      }
      let session = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password,
        code: code
      )
      #expect(!session.token.isEmpty)
      #expect(session.account == context.fixture.account)
      try await mega.fetchNodes { _ in }
      #expect(try await mega.account() == context.fixture.account)
      _ = try await mega.rootNode()
    }
  }

  /// MEGA-2: a Session resumes on another client, and is refused after logout.
  public static func sessionResumesUntilLogout(_ context: MegaContractContext) async {
    var first: (any MegaProtocol)?
    do {
      let signingIn = try await context.makeMega()
      first = signingIn
      let session = try await signingIn.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      #expect(!session.token.isEmpty)
      #expect(session.account == context.fixture.account)

      let second = try await context.makeMega()
      do {
        let resumedHandle = try await second.resume(session)
        #expect(resumedHandle == context.fixture.account.userHandle)
        await expectError(.nodesNotFetched) {
          _ = try await second.account()
        }
        try await second.fetchNodes { _ in }
        #expect(try await second.account() == context.fixture.account)
        _ = try await second.rootNode()
        try await second.logout()
      } catch {
        try? await second.logout()
        throw error
      }
      // fastLogin may mint a new Session ID, so close the one sign-in opened too.
      try? await signingIn.logout()
      first = nil

      let third = try await context.makeMega()
      await expectError(.sessionExpired) {
        _ = try await third.resume(session)
      }
      try? await third.logout()
    } catch {
      if let first {
        try? await first.logout()
      }
      Issue.record("Session scenario failed: \(error)")
    }
  }

  /// MEGA-3: a full fetch reports monotonic progress, then the tree reads back.
  public static func fetchReportsProgressAndReadsTree(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      let recorder = MegaProgressRecorder()
      try await mega.fetchNodes { progress in
        recorder.record(progress)
      }
      let events = recorder.events
      #expect(!events.isEmpty, "fetchNodes reported no progress")
      #expect(events.allSatisfy { $0.total > 0 }, "progress had an unknown total")
      for pair in zip(events, events.dropFirst()) {
        #expect(pair.0.loaded <= pair.1.loaded, "progress went backwards")
      }
      #expect(events.last?.isComplete == true, "progress never completed")

      let root = try await mega.rootNode()
      let expectedRoot = try #require(context.fixture.rootNode)
      #expect(root == expectedRoot, "Cloud Drive root")

      let rootChildren = try await mega.children(of: root.handle)
      for expected in context.fixture.children(of: root.handle) {
        #expect(
          rootChildren.contains {
            $0.handle == expected.handle && $0.name == expected.name && $0.kind == expected.kind
          },
          "root child \(expected.name)"
        )
      }

      let folder = try #require(context.fixture.folderNode)
      let folderChildren = try await mega.children(of: folder.handle)
      for expected in context.fixture.children(of: folder.handle) {
        #expect(
          folderChildren.contains {
            $0.handle == expected.handle && $0.name == expected.name && $0.kind == expected.kind
          },
          "child \(expected.name) of \(folder.name)"
        )
      }

      let expectedFile = try #require(context.fixture.fileNode)
      let file = try await mega.node(expectedFile.handle)
      #expect(file == expectedFile, "node \(expectedFile.name) by handle")
      let again = try await mega.node(expectedFile.handle)
      #expect(again == file, "a second read returned a different node")
    }
  }

  /// MEGA-4: the Account's user handle and email.
  public static func accountDetails(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let account = try await mega.account()
      #expect(account == context.fixture.account)
      let root = try await mega.rootNode()
      #expect(account.userHandle != root.handle, "the user handle is also a node handle")
    }
  }

  /// MEGA-5: reads are refused before `fetchNodes` and work after it.
  public static func readsRequireFetch(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      await expectError(.nodesNotFetched) {
        _ = try await mega.rootNode()
      }
      await expectError(.nodesNotFetched) {
        _ = try await mega.rubbishNode()
      }
      await expectError(.nodesNotFetched) {
        _ = try await mega.children(of: context.fixture.rootHandle)
      }
      await expectError(.nodesNotFetched) {
        _ = try await mega.node(context.fixture.fileHandle)
      }
      await expectError(.nodesNotFetched) {
        _ = try await mega.account()
      }
      try await mega.fetchNodes { _ in }
      _ = try await mega.rootNode()
      #expect(try await mega.account() == context.fixture.account)
    }
  }

  /// MEGA-6: a folder is created under its parent and removed for good.
  public static func foldersAreCreatedAndRemovedForGood(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      let name = "created-\(MegaTestRun.runID(at: Date()).suffix(8))"
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "create")
      ) { run in
        let created = try await mega.createFolder(named: name, in: run.handle)
        #expect(created.kind == .folder)
        #expect(created.parent == run.handle)
        #expect(created.name == name)

        let readBack = try await mega.node(created.handle)
        #expect(readBack == created)

        let children = try await mega.children(of: run.handle)
        #expect(children.contains { $0.handle == created.handle })

        try await mega.remove(created.handle)
        await expectError(.nodeNotFound(created.handle)) {
          _ = try await mega.node(created.handle)
        }
        let after = try await mega.children(of: run.handle)
        #expect(after.allSatisfy { $0.handle != created.handle })
      }
    }
  }

  /// MEGA-7: a run cleans up old run folders, makes its own and deletes it.
  public static func runFolderLifecycle(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)

      let now = Date()
      let oldName = MegaTestRun.runID(
        at: now.addingTimeInterval(-2 * MegaTestRun.maximumAge), suffix: "old")
      let freshName = MegaTestRun.runID(at: now, suffix: "fresh")
      let old = try await mega.createFolder(named: oldName, in: tests.handle)
      let fresh = try await mega.createFolder(named: freshName, in: tests.handle)

      try await MegaTestRun.prune(mega, testsFolder: tests, now: now)
      let afterPrune = try await mega.children(of: tests.handle)
      #expect(
        !afterPrune.contains { $0.handle == old.handle }, "the run folder older than a day survived"
      )
      #expect(afterPrune.contains { $0.handle == fresh.handle }, "a fresh run folder was deleted")
      for child in afterPrune {
        if let date = MegaTestRun.date(fromRunID: child.name) {
          #expect(
            date >= now.addingTimeInterval(-MegaTestRun.maximumAge),
            "stale run folder \(child.name)")
        }
      }

      var run: MegaNode?
      let runName = MegaTestRun.runID(at: now, suffix: "life")
      try await MegaTestRun.withRun(mega, testsFolder: tests, runID: runName) { folder in
        run = folder
        let nested = try await mega.createFolder(named: "nested", in: folder.handle)
        #expect(nested.parent == folder.handle)
        let inside = try await mega.children(of: folder.handle)
        #expect(inside.contains { $0.handle == nested.handle })
      }

      let finished = try #require(run)
      await expectError(.nodeNotFound(finished.handle)) {
        _ = try await mega.node(finished.handle)
      }
      let remaining = try await mega.children(of: tests.handle)
      #expect(
        remaining.allSatisfy { $0.handle != finished.handle },
        "the run folder survived its deletion")
      #expect(!remaining.contains { $0.name == runName })

      try await mega.remove(fresh.handle)
    }
  }

  static func withMega(
    _ context: MegaContractContext,
    _ body: (any MegaProtocol) async throws -> Void
  ) async {
    do {
      let mega = try await context.makeMega()
      do {
        try await body(mega)
      } catch {
        Issue.record("scenario failed: \(error)")
      }
      try? await mega.logout()
    } catch {
      Issue.record("could not make a MEGA client: \(error)")
    }
  }

  static func expectError(
    _ expected: MegaError,
    _ body: () async throws -> Void
  ) async {
    do {
      try await body()
      Issue.record("expected \(expected), but the call succeeded")
    } catch let error as MegaError {
      #expect(error == expected, "expected \(expected), got \(error)")
    } catch {
      Issue.record("expected \(expected), got \(error)")
    }
  }
}

private final class MegaProgressRecorder: @unchecked Sendable {
  private let state = Mutex<[MegaFetchProgress]>([])

  func record(_ progress: MegaFetchProgress) {
    state.withLock { events in
      events.append(progress)
    }
  }

  var events: [MegaFetchProgress] {
    state.withLock { events in
      events
    }
  }
}
