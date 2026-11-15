import Foundation
import KumoLogic

/// The debug commands and waits CONF-12's live scenario needs: a store rebuilt
/// from the SDK, and an Account whose writes fail retryably so an edit stays on
/// disk (ADR-0003, CONF-12).
extension LiveApp {
  /// Deletes the Account's item store, which the app rebuilds from the SDK with
  /// new identifiers and a new epoch before the system re-imports the items on
  /// disk. It answers the rebuilt store's size and epoch.
  @discardableResult
  func deleteItemStore(account: String) throws -> (itemCount: Int, epoch: String) {
    let answer = try sendDebug(
      .deleteItemStore(id: UUID(), account: account), timeout: 300)
    switch answer {
    case .itemStoreDeleted(_, let itemCount, let epoch):
      print("live rebuilt the item store: \(itemCount) items in epoch \(epoch)")
      return (itemCount, epoch)
    case .failure(_, let reason):
      throw LiveFailure.unexpected("the store rebuild failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected rebuild answer \(answer)")
    }
  }

  /// Answers the Account's extension requests retryably, as if MEGA were
  /// unreachable, while the app keeps its Session. A write made now stays on
  /// disk and never reaches MEGA (CONF-12).
  func setOffline(account: String, offline: Bool) throws {
    let answer = try sendDebug(
      .setOffline(id: UUID(), account: account, offline: offline), timeout: 30)
    guard case .offlineSet(_, let applied) = answer, applied == offline else {
      throw LiveFailure.unexpected("unexpected offline answer \(answer)")
    }
    print("live set \(account) offline: \(offline)")
  }

  /// Reads a Drive folder as a coordinated reader, which makes fileproviderd
  /// process the folder and its direct children: the header's way to force an
  /// import of on-disk items (`NSFileProviderReplicatedExtension.h:895-916`).
  func readDriveFolder(_ url: URL) throws {
    var coordinationError: NSError?
    NSFileCoordinator().coordinate(
      readingItemAt: url, options: [.withoutChanges], error: &coordinationError
    ) { coordinated in
      _ = try? FileManager.default.contentsOfDirectory(atPath: coordinated.path)
    }
    if let coordinationError {
      throw LiveFailure.unexpected("could not read \(url.path): \(coordinationError)")
    }
    print("live read the Drive folder \(url.lastPathComponent)")
  }

  /// Sends one extension request to the app over `kumo.sock`, as the extension
  /// would. The runner holds the same app group, so a live test can ask what a
  /// call the system still holds from the old store receives (CONF-12).
  func sendExtensionRequest(_ request: SocketRequest) throws -> SocketAnswer {
    let variant = Variant(
      appBundleID: LiveApp.bundleIdentifier,
      appGroup: appGroup,
      containerURL: containerURL
    )
    return try ExtensionSocketClient(path: variant.socketURL, timeout: 60)
      .exchange(request)
  }

  /// The retryable code a write's answer carries, or nil when it answered
  /// something else.
  func uploadFailureCode(_ answer: SocketAnswer) -> SocketUploadFailureCode? {
    if case .uploadFailure(_, _, let code) = answer { return code }
    return nil
  }

  /// Waits until the row at the path satisfies `predicate`.
  func waitForRow(
    account: String,
    path: String,
    timeout: TimeInterval = 120,
    where predicate: (DebugRow) -> Bool
  ) async throws -> DebugRow {
    let deadline = Date().addingTimeInterval(timeout)
    var last = "no answer"
    while Date() < deadline {
      do {
        let row = try readRow(account: account, path: path)
        if predicate(row) {
          return row
        }
        last = "row \(row.identifier) at \(row.name)"
      } catch {
        last = String(describing: error)
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("the row at \(path) never matched; last answer: \(last)")
  }

  /// Waits until `fileproviderctl evaluate` names the item the store's row does:
  /// the system creates the published cloud item a moment after its row.
  func waitForEvaluated(
    url: URL,
    identifier: String,
    timeout: TimeInterval = 180
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    var last = "no answer"
    while Date() < deadline {
      do {
        let item = try evaluate(path: url)
        if item.identifier == identifier {
          return item
        }
        last = "identifier \(item.identifier ?? "?")"
      } catch {
        last = String(describing: error)
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("\(url.path) never became \(identifier): \(last)")
  }

  /// Waits until `fileproviderctl evaluate` reports the item as downloaded or
  /// dataless.
  func waitForMaterialization(
    url: URL,
    downloaded: Bool,
    timeout: TimeInterval = 180
  ) async throws -> EvaluatedItem {
    let deadline = Date().addingTimeInterval(timeout)
    var last = "no answer"
    while Date() < deadline {
      do {
        let item = try evaluate(path: url)
        if item.isDownloaded == downloaded {
          return item
        }
        last = "isDownloaded \(item.isDownloaded.map(String.init) ?? "?")"
      } catch {
        last = String(describing: error)
      }
      try await Task.sleep(for: .milliseconds(500))
    }
    throw LiveFailure.unexpected(
      "\(url.path) never became \(downloaded ? "downloaded" : "a Placeholder"): \(last)"
    )
  }

  /// Waits until the file on disk satisfies `predicate`, which is how a file the
  /// system replaced with the cloud version is observed.
  func waitForFile(
    _ url: URL,
    timeout: TimeInterval = 180,
    _ predicate: (URL) throws -> Bool
  ) async throws -> URL {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if (try? predicate(url)) == true {
        return url
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("\(url.path) never matched its predicate")
  }

  /// Whether the file on disk holds exactly `bytes`.
  func waitForBytes(_ url: URL, _ bytes: Data, timeout: TimeInterval = 120) async throws -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let stored = try? Data(contentsOf: url), stored == bytes {
        return true
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    return false
  }

  /// Waits for a MEGA child of `folder` the predicate names, so a Conflicted
  /// copy's own name is read from MEGA rather than guessed.
  func waitForNode(
    in folder: MegaHandle,
    mega: any MegaProtocol,
    timeout: TimeInterval = 180,
    where predicate: (MegaNode) -> Bool
  ) async throws -> MegaNode {
    let deadline = Date().addingTimeInterval(timeout)
    var last = "no answer"
    while Date() < deadline {
      do {
        let children = try await mega.children(of: folder)
        if let found = children.first(where: predicate) {
          return found
        }
        last = "\(children.count) children: \(children.map(\.name).joined(separator: ", "))"
      } catch {
        last = String(describing: error)
      }
      try await Task.sleep(for: .milliseconds(250))
    }
    throw LiveFailure.unexpected("MEGA listed no matching item; \(last)")
  }
}
