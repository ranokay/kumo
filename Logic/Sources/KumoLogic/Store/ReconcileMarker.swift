import Foundation

/// A record beside an Account's item store that the store owes a
/// reconciliation with MEGA's whole tree. It is a file, not a row, because the
/// events that set it are the ones where the store could not be written or its
/// writes were being dropped: a change batch whose write failed, and a reload
/// whose end never came. Only a reconciliation that committed clears it.
struct ReconcileMarker: Sendable {
  let url: URL

  init(storeURL: URL) {
    url = URL(fileURLWithPath: storeURL.path + ".needs-reconcile")
  }

  var isSet: Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  /// Best effort: on a full disk this write can fail too, and the applier's
  /// queue then still holds the change for as long as the process lives.
  func set() {
    guard !isSet else { return }
    FileManager.default.createFile(atPath: url.path, contents: nil)
  }

  func clear() {
    try? FileManager.default.removeItem(at: url)
  }
}
