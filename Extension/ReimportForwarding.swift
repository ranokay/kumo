@preconcurrency import FileProvider
import Foundation
import KumoLogic

/// The `.mayAlreadyExist` half of `createItem`: the system is re-offering an
/// item that is on disk after the Account's store was lost, so the app matches
/// it to a rebuilt row before anything is uploaded (ADR-0003, CONF-12).

/// Asks the app whether the system's `.mayAlreadyExist` create is an item the
/// rebuilt store already has. `true` means the completion was called: the system
/// adopts the row, and a stale file is fetched again. `false` leaves the
/// ordinary creation to run, which is how a Mac-only file or one MEGA lost is
/// uploaded (ADR-0003, ADR-0005, CONF-12).
func answerReimport(_ request: CreateRequest) throws -> Bool {
  var scratch: URL?
  if request.kind == .file, let contents = request.contents {
    // The app fingerprints the bytes, and the system's own file is outside its
    // sandbox, so the content is cloned into the app group first.
    let url = request.stagingURL
      .appendingPathComponent("\(UUID().uuidString.lowercased()).reimport")
    try FileCloner.replaceClone(from: contents, to: url)
    scratch = url
  }
  defer {
    if let scratch {
      try? FileManager.default.removeItem(at: scratch)
    }
  }
  let answer = try request.connection.reimport(
    id: UUID(),
    domain: request.domainIdentifier,
    parent: request.parent?.hex,
    name: request.name,
    kind: request.kind,
    path: scratch?.path,
    inTrash: request.inTrash
  )
  guard let item = answer.item else {
    if request.kind == .file, request.contents == nil {
      // A dataless file the store has no row for: its cloud item is gone, and
      // there are no bytes on disk to keep. `noSuchItem` lets the system drop
      // the empty placeholder; answering retryably would leave its disk import
      // waiting forever (CONF-12).
      request.completion.call(nil, [], false, NSFileProviderError(.noSuchItem))
      return true
    }
    return false
  }
  request.completion.call(
    FileProviderItem(ItemPresentation.present(item.stored)),
    [],
    answer.fetchContent,
    nil
  )
  return true
}
