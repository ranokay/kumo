import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The engine events the notification rules read: a finished file upload posts
/// under the finished-uploads switch, and a folder is not a finished upload
/// (user story 159).
@Suite("Account notifications")
struct AccountNotificationTests {
  @Test("NOTIF-3: a finished file upload sends one finished-upload event")
  func aFinishedUploadSendsOneEvent() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: "notified.txt",
      kind: .file
    )
    let staged = try stageUpload(
      Data("a file that finishes".utf8), for: pending.identifier, in: harness)

    _ = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: context.documents.identifier,
      name: "notified.txt",
      kind: .file,
      stagedPath: staged
    )

    let events = await waitForEvents(harness, count: 1)
    #expect(events.count == 1)
    guard case .finishedUpload(let account, let name, _) = events.first else {
      Issue.record("the finished upload sent another event")
      return
    }
    #expect(account == harness.fixture.account.email)
    #expect(name == "notified.txt")
  }

  @Test("NOTIF-3: a folder upload sends no finished-upload event")
  func aFolderSendsNoEvent() async throws {
    let harness = try makeHarness()
    defer { try? FileManager.default.removeItem(at: harness.directory) }
    let context = try await signInForUploads(harness)
    let template = UUID().uuidString
    let pending = try await harness.engine.beginCreation(
      template: template,
      parent: context.documents.identifier,
      name: "notified-folder",
      kind: .folder
    )

    _ = try await harness.engine.upload(
      item: pending.identifier,
      template: template,
      parent: context.documents.identifier,
      name: "notified-folder",
      kind: .folder,
      stagedPath: nil
    )

    #expect((harness.notifier as? RecordingNotifier)?.events.isEmpty == true)
  }

  /// The finished upload's event is sent off the upload's call, so the test
  /// waits for it instead of reading at the instant the call returns.
  private func waitForEvents(
    _ harness: Harness,
    count: Int,
    timeout: TimeInterval = 2
  ) async -> [NotificationEvent] {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      let events = (harness.notifier as? RecordingNotifier)?.events ?? []
      if events.count >= count {
        return events
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return (harness.notifier as? RecordingNotifier)?.events ?? []
  }
}
