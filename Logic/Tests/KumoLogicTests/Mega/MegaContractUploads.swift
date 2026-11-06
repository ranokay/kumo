import Foundation
import KumoLogic
import Synchronization
import Testing

extension MegaContract {
  /// A new file uploads through the same protocol call the app uses, reports
  /// monotonic progress that ends complete, and is in its folder. MEGA-13.
  public static func uploadsANewFile(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "upload")
      ) { run in
        let contents = Data("the app uploads this file \(UUID().uuidString)".utf8)
        let local = try writeUploadFile(contents)
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let recorder = UploadProgressLog()

        let node = try await mega.uploadFile(
          at: local,
          named: "uploaded.txt",
          in: run.handle,
          progress: recorder.record
        )

        #expect(node.kind == .file)
        #expect(node.name == "uploaded.txt")
        #expect(node.parent == run.handle)
        #expect(node.size == Int64(contents.count))
        let readBack = try await mega.node(node.handle)
        #expect(readBack == node)
        let children = try await mega.children(of: run.handle)
        #expect(children.contains { $0.handle == node.handle })
        let events = recorder.events
        #expect(!events.isEmpty, "the upload reported no progress")
        for pair in zip(events, events.dropFirst()) {
          #expect(pair.0.transferred <= pair.1.transferred, "upload progress went backwards")
        }
        #expect(events.last?.transferred == Int64(contents.count))
        #expect(events.last?.total == Int64(contents.count))
      }
    }
  }

  /// A second upload of the same name becomes a new Version: a new handle, one
  /// file in the folder, and the earlier Version kept under it when versioning
  /// is on. The Account's setting is restored on every path. MEGA-14.
  public static func uploadsANewVersion(_ context: MegaContractContext) async {
    var writer: (any MegaProtocol)?
    var original: Bool?
    do {
      let writing = try await context.makeMega()
      writer = writing
      _ = try await writing.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await writing.fetchNodes { _ in }
      original = try await writing.fileVersioning()
      try await writing.setFileVersioning(true)
      let root = try await writing.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(writing, root: root)
      try await MegaTestRun.withRun(
        writing,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "versionupload")
      ) { run in
        let firstContents = Data("version one".utf8)
        let secondContents = Data("version two, longer than the first".utf8)
        let local = try writeUploadFile(firstContents)
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let first = try await writing.uploadFile(
          at: local, named: "edited.txt", in: run.handle)
        try secondContents.write(to: local)
        let second = try await writing.uploadFile(
          at: local, named: "edited.txt", in: run.handle)

        #expect(second.handle != first.handle, "a new Version kept its handle")
        #expect(second.size == Int64(secondContents.count))
        let children = try await writing.children(of: run.handle)
        let current = children.filter { $0.name == "edited.txt" }
        #expect(current.count == 1, "the folder holds \(current.count) files of that name")
        #expect(current.first?.handle == second.handle)
        let old = try await writing.node(first.handle)
        #expect(old.parent == second.handle, "MEGA did not keep the earlier Version")
      }
    } catch {
      Issue.record("upload new-Version scenario failed: \(error)")
    }
    if let original, let writer {
      do {
        try await writer.setFileVersioning(original)
        #expect(try await writer.fileVersioning() == original)
      } catch {
        Issue.record("restoring the Account's versioning setting failed: \(error)")
      }
    }
    try? await writer?.logout()
  }

  /// A new folder uploads and holds a file. MEGA-15.
  public static func uploadsANewFolder(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "folderupload")
      ) { run in
        let folder = try await mega.createFolder(named: "uploaded folder", in: run.handle)
        #expect(folder.kind == .folder)
        #expect(folder.parent == run.handle)

        let local = try writeUploadFile(Data("inside the new folder".utf8))
        defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
        let file = try await mega.uploadFile(
          at: local, named: "inside.txt", in: folder.handle)
        #expect(file.parent == folder.handle)

        let children = try await mega.children(of: folder.handle)
        #expect(children.contains { $0.handle == file.handle })
      }
    }
  }

  /// MEGA holds two files in one folder whose names differ only in case, and a
  /// second pair that differ only in Unicode normalization; `children` reports
  /// both of each with their exact names. MEGA-19.
  public static func listsNamesThatClashOnTheMac(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not progress.
      }
      let root = try await mega.rootNode()
      let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
      try await MegaTestRun.withRun(
        mega,
        testsFolder: tests,
        runID: MegaTestRun.runID(at: Date(), suffix: "names")
      ) { run in
        let suffix = UUID().uuidString.prefix(6)
        // Uploads go through `getovnode`, which folds names to NFC, so an NFC
        // upload after an NFD one would become its Version. A rename sends NFC
        // without that lookup, which is how MEGA ends up holding both.
        let caseFirst = try await upload(
          mega, name: "Case-\(suffix).txt", in: run)
        let caseSecond = try await upload(
          mega, name: "case-\(suffix).txt", in: run)
        let nfdName = "cafe\u{0301}-\(suffix).txt"
        let nfcName = "café-\(suffix).txt"
        let nfd = try await upload(mega, name: nfdName, in: run)
        let renamed = try await upload(
          mega, name: "renamed-\(suffix).txt", in: run)
        let nfc = try await mega.rename(renamed.handle, to: nfcName)
        #expect(nfc.name == nfcName, "MEGA kept another spelling of the new name")

        let nodes = [caseFirst, caseSecond, nfd, nfc]
        let children = try await mega.children(of: run.handle)
        for node in nodes {
          #expect(
            children.contains { $0.handle == node.handle && $0.name == node.name },
            "children lost \(node.name)")
        }
        #expect(Set(nodes.map(\.handle)).count == nodes.count)
      }
    }
  }

  static func upload(
    _ mega: any MegaProtocol,
    name: String,
    in folder: MegaNode
  ) async throws -> MegaNode {
    let local = try writeUploadFile(Data("the bytes of \(name)".utf8))
    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
    return try await mega.uploadFile(at: local, named: name, in: folder.handle)
  }

  static func writeUploadFile(_ contents: Data) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("kumo-upload-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("upload.txt")
    try contents.write(to: url)
    return url
  }
}

private final class UploadProgressLog: @unchecked Sendable {
  private let state = Mutex<[MegaTransferProgress]>([])

  func record(_ value: MegaTransferProgress) {
    state.withLock { $0.append(value) }
  }

  var events: [MegaTransferProgress] {
    state.withLock { $0 }
  }
}
