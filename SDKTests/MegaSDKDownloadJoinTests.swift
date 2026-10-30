import Foundation
import KumoLogic
import Synchronization
import Testing

/// The SDK resumes its cached downloads by itself after a restart. A Finder
/// fetch of the same file must join that transfer, not start a duplicate the
/// SDK refuses with API_EEXIST.
@Suite("SDK download join")
struct MegaSDKDownloadJoinTests {
  @Test func aSecondDownloadOfAnActiveFileJoinsIt() async throws {
    let account = TestAccount.all[0]
    let credentials = try account.credentials()
    let directory = try TemporaryDirectory()
    defer { directory.remove() }
    let mega = MegaSDKAdapter(cacheDirectory: try directory.makeCacheDirectory())

    do {
      _ = try await mega.signIn(email: credentials.email, password: credentials.password)
      try await mega.fetchNodes { _ in }
      let handle = try #require(account.fixture.cancelFileHandle)
      let destination = directory.url.appendingPathComponent("joined.mp4")
      let firstToken = MegaDownloadToken()
      let secondToken = MegaDownloadToken()
      let firstProgress = ProgressCounter()
      let secondProgress = ProgressCounter()

      let first = Task { () -> String in
        do {
          try await mega.download(handle, as: firstToken, to: destination) { progress in
            firstProgress.record(progress)
          }
          return "finished"
        } catch {
          return String(describing: error)
        }
      }
      #expect(await waitFor { firstProgress.count > 0 })

      let second = Task { () -> String in
        do {
          try await mega.download(handle, as: secondToken, to: destination) { progress in
            secondProgress.record(progress)
          }
          return "finished"
        } catch {
          return String(describing: error)
        }
      }
      #expect(
        await waitFor { secondProgress.count > 0 },
        "the second download never received the joined transfer's progress")

      await mega.cancelDownload(handle, as: secondToken)
      let firstResult = await first.value
      let secondResult = await second.value
      #expect(firstResult.contains("cancelled"), "the first call ended \(firstResult)")
      #expect(secondResult.contains("cancelled"), "the joined call ended \(secondResult)")
      try await mega.logout()
    } catch {
      try? await mega.logout()
      throw error
    }
  }

  private func waitFor(timeout: TimeInterval = 30, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return false
  }
}

private final class ProgressCounter: Sendable {
  private let state = Mutex<Int>(0)

  var count: Int {
    state.withLock { $0 }
  }

  func record(_ progress: MegaTransferProgress) {
    state.withLock { $0 += 1 }
  }
}
