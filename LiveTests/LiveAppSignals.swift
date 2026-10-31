import Foundation
import KumoLogic

/// The named stop point and the row lookup FEED's live tests use.
extension LiveApp {
  /// The row, or nil when the store has no item at the path.
  func row(account: String, path: String) throws -> DebugRow? {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .readRow(id: UUID(), account: account, path: path)
    )
    switch answer {
    case .row(_, let row):
      return row
    case .failure(_, let reason):
      if reason.hasPrefix("no item-store row") {
        return nil
      }
      throw LiveFailure.unexpected("read row failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected row answer \(answer)")
    }
  }

  /// A named stop point: holds the Drive's working-set signal until released.
  func holdWorkingSetSignal(account: String) throws {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .holdWorkingSetSignal(id: UUID(), account: account)
    )
    guard case .signalHeld = answer else {
      throw LiveFailure.unexpected("unexpected hold answer \(answer)")
    }
    print("live held the working-set signal for \(account)")
  }

  /// fileproviderd's user-visible URL for an item identifier, without listing
  /// the item's folder.
  func visibleURL(account: String, item: String) throws -> URL {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .visibleItem(id: UUID(), account: account, item: item)
    )
    switch answer {
    case .visibleItem(_, let path):
      return URL(fileURLWithPath: path)
    case .failure(_, let reason):
      throw LiveFailure.unexpected("visible item failed: \(reason)")
    default:
      throw LiveFailure.unexpected("unexpected visible-item answer \(answer)")
    }
  }

  func releaseWorkingSetSignal(account: String) throws {
    let answer = try DebugSocketClient(path: socketURL, token: token, timeout: 30).send(
      .releaseWorkingSetSignal(id: UUID(), account: account)
    )
    guard case .signalReleased = answer else {
      throw LiveFailure.unexpected("unexpected release answer \(answer)")
    }
    print("live released the working-set signal for \(account)")
  }

}
