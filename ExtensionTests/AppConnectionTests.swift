@preconcurrency import FileProvider
import Foundation
import KumoLogic
import Synchronization
import Testing

@Suite("Extension downloads")
struct AppConnectionTests {
  @Test("OPEN-1, OPEN-7: a fetch follows the app's byte counts and returns its item")
  func aFetchFollowsTheAppsByteCountsAndReturnsItsItem() async throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let handle = MegaHandle(0xFFFF_0000_0000_0001)
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: handle,
      holds: true
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (progress, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(app.waitUntilHeld())
    #expect(await poll { progress.completedUnitCount == 38 })
    app.release()

    #expect(expectation.wait())
    #expect(progress.completedUnitCount == 76)
    #expect(expectation.url == app.stagedPath)
    let item = try #require(expectation.item)
    let version = try #require(item.itemVersion)
    #expect(item.itemIdentifier.rawValue == fixture.fileIdentifier.hex)
    #expect(
      version.contentVersion == Data(handle.hex.utf8),
      "the item did not carry the downloaded content version")
    #expect(
      version.contentVersion != Data(fixture.file.handle.hex.utf8),
      "the item carried the store row's handle instead of the downloaded one")
  }

  @Test("OPEN-4: cancelling the fetch sends cancel and ends with NSUserCancelledError")
  func cancellingTheFetchSendsCancelAndEndsWithNSUserCancelledError() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      holds: true
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (progress, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(app.waitUntilHeld())
    progress.cancel()

    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSCocoaErrorDomain)
    #expect(error.code == NSUserCancelledError)
    #expect(app.cancelledRequests == 1)
    #expect(app.deliveredAnswers == 0, "the fake app answered the cancelled fetch with contents")
  }

  @Test("OPEN-6: an app failure becomes serverUnreachable")
  func anAppFailureBecomesServerUnreachable() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let app = try FakeExtensionApp(
      socketURL: fixture.variant.socketURL,
      staged: try fixture.stagedFile(),
      handle: fixture.file.handle,
      options: .init(answersFailure: true)
    )
    defer { app.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(variant: fixture.variant, launcher: RecordingAppLauncher())
    )

    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    let error = try #require(expectation.error as NSError?)
    #expect(error.domain == NSFileProviderErrorDomain)
    #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
    // UPLOAD-6 and #25: Kumo's reason travels in the error's userInfo, which is
    // what the reading app can show in its alert.
    #expect(error.userInfo[NSLocalizedDescriptionKey] as? String == "no MEGA")
    #expect(error.userInfo[NSLocalizedFailureReasonErrorKey] as? String == "no MEGA")
  }

  @Test("OPEN-6: a launch brings the app up and the same call returns the staged file")
  func aLaunchBringsTheAppUpAndTheSameCallReturnsTheStagedFile() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let handle = MegaHandle(0xFFFF_0000_0000_0002)
    let box = AppServerBox()
    let launcher = RecordingAppLauncher {
      box.server = try? FakeExtensionApp(
        socketURL: fixture.variant.socketURL,
        staged: staged,
        handle: handle,
        holds: false
      )
    }
    defer { box.server?.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        launchWait: 5
      )
    )

    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    #expect(launcher.launchCount == 1)
    #expect(expectation.url == staged)
    #expect(expectation.error == nil)
  }

  @Test("OPEN-6: a second launch inside the minute is refused and the next one is allowed")
  func aSecondLaunchInsideTheMinuteIsRefusedAndTheNextOneIsAllowed() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let clock = ManualKumoClock()
    let seeded = AppLaunchLimiter(stampURL: fixture.variant.appLaunchStampURL)
    #expect(seeded.claimLaunch(now: clock.now))
    let box = AppServerBox()
    let launcher = RecordingAppLauncher {
      box.server = try? FakeExtensionApp(
        socketURL: fixture.variant.socketURL,
        staged: staged,
        handle: fixture.file.handle,
        holds: false
      )
    }
    defer { box.server?.stop() }

    // The socket stays down and the stamp is fresh: no launch, an answer.
    for _ in 0..<2 {
      let provider = fixture.extensionInstance(
        connection: AppConnection(
          variant: fixture.variant,
          launcher: launcher,
          clock: clock,
          launchWait: 0.2
        )
      )
      let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
      #expect(expectation.wait())
      let error = try #require(expectation.error as NSError?)
      #expect(error.code == NSFileProviderError.serverUnreachable.rawValue)
    }
    #expect(launcher.launchCount == 0)

    clock.advance(by: 61)
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        clock: clock,
        launchWait: 5
      )
    )
    let (_, expectation) = startFetch(provider, item: fixture.fileIdentifier.hex)
    #expect(expectation.wait())
    #expect(launcher.launchCount == 1)
    #expect(expectation.url == staged)
  }

  @Test("OPEN-6: a second fetch waits for the launch the first started")
  func aSecondFetchWaitsForTheLaunchTheFirstStarted() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let staged = try fixture.stagedFile()
    let box = AppServerBox()
    let launcher = RecordingAppLauncher {
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
        box.server = try? FakeExtensionApp(
          socketURL: fixture.variant.socketURL,
          staged: staged,
          handle: fixture.file.handle,
          holds: false
        )
      }
    }
    defer { box.server?.stop() }
    let provider = fixture.extensionInstance(
      connection: AppConnection(
        variant: fixture.variant,
        launcher: launcher,
        launchWait: 5
      )
    )

    let (_, first) = startFetch(provider, item: fixture.fileIdentifier.hex)
    let deadline = Date().addingTimeInterval(5)
    while launcher.launchCount == 0, Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    let (_, second) = startFetch(provider, item: fixture.fileIdentifier.hex)

    #expect(first.wait())
    #expect(second.wait())
    #expect(first.url == staged)
    #expect(second.url == staged)
    #expect(launcher.launchCount == 1, "the second fetch launched Kumo again")
  }

  @Test("OPEN-6: only one concurrent claim of the launch minute succeeds")
  func onlyOneConcurrentClaimSucceeds() throws {
    let fixture = try ExtensionFixture()
    defer { fixture.remove() }
    let limiter = AppLaunchLimiter(stampURL: fixture.variant.appLaunchStampURL)
    let now = Date()
    let results = Mutex<[Bool]>([])
    let group = DispatchGroup()
    for _ in 0..<8 {
      group.enter()
      DispatchQueue.global().async {
        let claimed = limiter.claimLaunch(now: now)
        results.withLock { $0.append(claimed) }
        group.leave()
      }
    }
    #expect(group.wait(timeout: .now() + 5) == .success)
    #expect(results.withLock { $0.filter { $0 }.count } == 1)
  }

  private func startFetch(
    _ provider: KumoFileProviderExtension,
    item: String
  ) -> (Progress, FetchExpectation) {
    let expectation = FetchExpectation()
    let progress = provider.fetchContents(
      for: NSFileProviderItemIdentifier(item),
      version: nil,
      request: NSFileProviderRequest()
    ) { url, item, error in
      expectation.finish(url: url, item: item, error: error)
    }
    return (progress, expectation)
  }

  private func poll(
    timeout: TimeInterval = 5,
    _ condition: () -> Bool
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}

/// A clock the launch limiter tests move by hand.
