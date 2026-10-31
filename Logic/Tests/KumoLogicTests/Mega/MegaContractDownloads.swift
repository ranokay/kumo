import Foundation
import KumoLogic
import KumoMegaFake
import Synchronization
import Testing

extension MegaContract {
  /// MEGA-9: a download writes the file's bytes and reports monotonic progress
  /// that ends complete.
  public static func downloadsBytesAndProgress(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let node = try #require(context.fixture.fileNode)
      let directory = try downloadDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let destination = directory.appendingPathComponent(node.name)

      let recorder = MegaDownloadRecorder()
      try await mega.download(node.handle, as: MegaDownloadToken(), to: destination) {
        progress in
        recorder.record(progress)
      }

      let events = recorder.events
      #expect(!events.isEmpty, "the download reported no progress")
      for pair in zip(events, events.dropFirst()) {
        #expect(pair.0.transferred <= pair.1.transferred, "download progress went backwards")
      }
      #expect(events.last?.transferred ?? 0 >= events.last?.total ?? 0, "progress never completed")

      let data = try Data(contentsOf: destination)
      #expect(Int64(data.count) == node.size, "the downloaded file is not the node's size")
      if let expected = context.fixture.fileContents[node.handle] {
        #expect(data == expected, "the downloaded bytes are not the file's")
      }
    }
  }

  /// MEGA-10: a cancelled download stops and leaves no complete file.
  public static func downloadCancels(_ context: MegaContractContext) async {
    guard let handle = context.fixture.cancelFileHandle,
      let node = context.fixture.node(handle)
    else {
      return
    }
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let directory = try downloadDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let destination = directory.appendingPathComponent(node.name)
      let recorder = MegaDownloadRecorder()
      let token = MegaDownloadToken()

      let download = Task { () -> String in
        do {
          try await mega.download(handle, as: token, to: destination) { progress in
            recorder.record(progress)
          }
          return "finished"
        } catch {
          return String(describing: error)
        }
      }

      let started = await waitForProgress(recorder)
      #expect(started, "the download never started")
      await mega.cancelDownload(handle, as: token)
      let result = await download.value
      #expect(result.contains("cancelled"), "the download ended with \(result)")

      let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
      let size = (attributes?[.size] as? Int64) ?? 0
      #expect(size < (node.size ?? 0), "the cancelled download left its bytes")
    }
  }

  private static func downloadDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-download-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private static func waitForProgress(
    _ recorder: MegaDownloadRecorder,
    timeout: TimeInterval = 15
  ) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if !recorder.events.isEmpty { return true }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return false
  }
}

private final class MegaDownloadRecorder: @unchecked Sendable {
  private let state = Mutex<[MegaTransferProgress]>([])

  func record(_ progress: MegaTransferProgress) {
    state.withLock { events in
      events.append(progress)
    }
  }

  var events: [MegaTransferProgress] {
    state.withLock { events in
      events
    }
  }
}

extension MegaContract {
  /// MEGA-11: both test Accounts hold the sample tree, so both report used
  /// storage, and neither is over quota.
  public static func accountStorage(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let details = try await mega.accountDetails()
      #expect(details.storageUsed > 0, "the Account reported no used storage")
      #expect(
        details.storageTotal > details.storageUsed,
        "the Account's total \(details.storageTotal) does not exceed its used \(details.storageUsed)"
      )
    }
  }

  /// MEGA-12: both test Accounts are far from full, so MEGA reports green. A
  /// mapping mistake such as raw 0 becoming orange fails here.
  public static func accountStorageIsGreen(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let state = try await mega.storageState()
      #expect(state == .green, "the Account's storage state is \(state), not green")
    }
  }
}
