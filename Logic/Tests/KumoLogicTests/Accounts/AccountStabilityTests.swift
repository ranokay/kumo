import Foundation
import KumoLogic
import KumoMegaFake
import Testing

@Suite("Account stability")
struct AccountStabilityTests {
  @Test func waitingUntilStableCallsFileProviderThenReturns() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: "/Users/test/Library/CloudStorage/Kumo-kumo@example.com"
      )
    ])

    _ = try await harness.engine.waitUntilStable(timeout: 5)

    #expect(harness.manager.stabilizationCalls == [harness.engine.domainIdentifier])
  }

  @Test func aTurnedOffDriveFailsBeforeWaiting() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    harness.manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "Kumo Dev Debug",
        userEnabled: false,
        finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
      )
    ])

    do {
      _ = try await harness.engine.waitUntilStable(timeout: 5)
      Issue.record("a turned-off Drive was waited on")
    } catch let error as AccountEngine.StabilityError {
      #expect(
        error
          == .driveTurnedOff(
            displayName: "Kumo Dev Debug",
            finderPath: "/Users/test/Library/CloudStorage/Kumo-KumoDevDebug"
          )
      )
    }
    #expect(harness.manager.stabilizationCalls.isEmpty)
  }

  @Test func aFileProviderWaitFailureIsReported() async throws {
    let root = try makeTemporaryDirectory("engine-stability-failure")
    defer { try? FileManager.default.removeItem(at: root) }
    let manager = RecordingFileProviderManager(
      storeDirectory: root.appendingPathComponent("ItemStore", isDirectory: true),
      stabilizationError: PendingWorkError.timedOut
    )
    let harness = try makeHarness(directory: root, manager: manager)
    manager.setStates([
      FileProviderDomainState(
        identifier: harness.engine.domainIdentifier,
        displayName: "kumo@example.com",
        userEnabled: true,
        finderPath: nil
      )
    ])

    do {
      _ = try await harness.engine.waitUntilStable(timeout: 5)
      Issue.record("a failed waitForStabilization was ignored")
    } catch let error as AccountEngine.StabilityError {
      guard case .systemWaitFailed = error else {
        Issue.record("unexpected stability error \(error)")
        return
      }
    }
  }

  @Test func readingARowByPathUsesTheAccountStore() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    _ = try await harness.engine.signIn(
      email: harness.fixture.account.email,
      password: MegaFixtures.fakePassword
    )

    let row = try #require(try await harness.engine.readRow(at: "Documents/budget.csv"))
    #expect(row.name == "budget.csv")
    #expect(row.size == 76)
  }
}
