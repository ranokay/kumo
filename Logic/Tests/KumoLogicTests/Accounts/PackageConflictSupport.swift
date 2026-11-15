import Foundation
import KumoMegaFake
import Testing

@testable import KumoLogic

/// The TextEdit package the CONF-9 tests conflict inside: a document file and
/// two unchanged attachments below a folder (ADR-0005).
struct SeededPackage {
  let package: MegaNode
  let attachments: MegaNode
  let text: MegaNode
  let note: MegaNode
  let form: MegaNode
  let packageRow: StoredItem
  let textRow: StoredItem
  let noteRow: StoredItem
  let formRow: StoredItem
}

/// Seeds `Notes.rtfd` in Documents with `TXT.rtf`, `Attachments/note.txt` and
/// `Attachments/form.txt`, and waits for every row.
func seedPackage(
  _ context: UploadTestContext,
  _ client: FakeMega,
  name: String = "Notes.rtfd"
) async throws -> SeededPackage {
  let package = try await client.createFolder(named: name, in: context.documents.handle)
  let text = try await uploadVersion(
    client, name: "TXT.rtf", in: package.handle, contents: "MEGA's first text")
  let attachments = try await client.createFolder(named: "Attachments", in: package.handle)
  let note = try await uploadVersion(
    client, name: "note.txt", in: attachments.handle, contents: "the first note")
  let form = try await uploadVersion(
    client, name: "form.txt", in: attachments.handle, contents: "the first form")
  let packageRow = try #require(await waitForItem(context.reader, at: ["Documents", name]))
  let textRow = try #require(
    await waitForItem(context.reader, at: ["Documents", name, "TXT.rtf"]))
  let noteRow = try #require(
    await waitForItem(context.reader, at: ["Documents", name, "Attachments", "note.txt"]))
  let formRow = try #require(
    await waitForItem(context.reader, at: ["Documents", name, "Attachments", "form.txt"]))
  return SeededPackage(
    package: package, attachments: attachments, text: text, note: note, form: form,
    packageRow: packageRow,
    textRow: textRow, noteRow: noteRow, formRow: formRow)
}

/// The bytes MEGA holds for one node, as a download serves them.
func packageContents(_ handle: MegaHandle, _ client: FakeMega) async throws -> String {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("kumo-package-\(UUID().uuidString)")
  try await client.download(handle, as: MegaDownloadToken(), to: url) { _ in
    // The comparison needs the bytes, not the progress.
  }
  defer { try? FileManager.default.removeItem(at: url) }
  return try String(contentsOf: url, encoding: .utf8)
}

/// Waits for a row at a path, because the feed's batch lands a moment after the
/// fake's write returns.
func waitForItem(
  _ reader: ItemStoreReader,
  at path: [String],
  timeout: TimeInterval = 5
) async -> StoredItem? {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let row = try? reader.item(at: path) {
      return row
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return nil
}

/// Waits for the copy name a package resolution recorded, which it writes
/// before it takes the package's saves over.
func waitForRecordedCopyName(
  _ reader: ItemStoreReader,
  identifier: ItemIdentifier,
  timeout: TimeInterval = 10
) async -> String? {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if let edit = try? reader.stagedEdit(identifier: identifier),
      edit.conflicted, let name = edit.copyName
    {
      return name
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return nil
}

/// Waits until the app asked the system to download an item, which it does once
/// the published tree's rows are all written.
func waitForDownloadRequest(
  _ manager: RecordingFileProviderManager,
  _ identifier: String,
  timeout: TimeInterval = 3
) async -> Bool {
  let deadline = Date().addingTimeInterval(timeout)
  while Date() < deadline {
    if manager.downloadRequests.contains(identifier) {
      return true
    }
    try? await Task.sleep(for: .milliseconds(10))
  }
  return manager.downloadRequests.contains(identifier)
}

/// Runs work while moving the manual clock, so the engine's short waits wake.
/// The clock is the one the test injected, so nothing waits on wall time.
func withAdvancingClock<T>(
  _ clock: ManualKumoClock,
  _ body: @escaping () async throws -> T
) async throws -> T {
  let advance = Task {
    while !Task.isCancelled {
      clock.advance(by: 0.05)
      try? await Task.sleep(for: .milliseconds(5))
    }
  }
  defer { advance.cancel() }
  return try await body()
}
