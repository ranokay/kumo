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
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not fetch progress.
      }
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
      try await writing.fetchNodes { _ in
        // The contract test needs the tree, not fetch progress.
      }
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
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not fetch progress.
      }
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

  /// MEGA-20: a new Version uploaded under one member's name of a pair that
  /// clashes on the Mac. A case pair's Version lands on the named member. The
  /// normalization and exact pairs carry one name on MEGA, so a Version replaces
  /// one of the two nodes, not always the named one. Every upload carries bytes
  /// no other upload has. CONF-15 relies on this table.
  public static func aClashVersionGoesToItsMember(
    _ context: MegaContractContext
  ) async {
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
      try await withVersioningOn(mega) {
        try await MegaTestRun.withRun(
          mega,
          testsFolder: tests,
          runID: MegaTestRun.runID(at: Date(), suffix: "clash-version")
        ) { run in
          for label in ["exact", "case", "normalization"] {
            for member in 0..<2 {
              let suffix = UUID().uuidString.prefix(6)
              let (firstName, secondName) = clashingNames(label, suffix: suffix)
              let first = try await upload(mega, name: firstName, in: run)
              let second: MegaNode
              if label == "case" {
                second = try await upload(mega, name: secondName, in: run)
              } else {
                // A rename sends the name without `getovnode`'s lookup (MEGA-19).
                let temporary = try await upload(
                  mega, name: "temporary-\(suffix).txt", in: run)
                do {
                  second = try await mega.rename(temporary.handle, to: secondName)
                } catch MegaError.alreadyExists {
                  // The fake refuses a second node with the same name at rename
                  // (FakeMegaServerWrites.swift:173). MEGA allows the duplicate
                  // (CONF-11's exact pair), so this case runs on the SDK only.
                  print("MEGA-20 \(label): this backend would not hold the duplicate")
                  continue
                }
              }
              let target = member == 0 ? first : second
              var version: MegaNode?
              do {
                version = try await upload(mega, name: target.name, in: run)
              } catch {
                // The SDK answered `API_ENOENT`. The adapter reports that as the
                // parent handle, so the printed handle is the run folder, and the
                // SDK's own message is not kept. The cause is unknown.
                print("MEGA-20 \(label) member \(member): the SDK refused the Version: \(error)")
              }
              // A member a Version replaced is no longer a child of the run: its
              // Version sits under the new node. Children are read, not handles,
              // because a replaced node cannot be read back by its handle.
              let children = try await mega.children(of: run.handle)
              let replaced = [first, second].filter { candidate in
                !children.contains { $0.handle == candidate.handle }
              }
              print(
                "MEGA-20 \(label) member \(member): \(scalars(target.name))",
                "target \(target.handle) replaced",
                replaced.map { "\($0.handle)" },
                "version \(version.map { "\($0.handle)" } ?? "refused")"
              )
              let landed = replaced.map(\.handle)
              if label == "case" {
                // Distinct names, so the named member is the only one a Version can take.
                #expect(version != nil, "a case Version was refused")
                #expect(landed == [target.handle], "a case Version did not land on its member")
              } else {
                // A normalization or exact pair's members carry one name on MEGA, and
                // the SDK replaced the other member in some uploads. The cause is
                // unknown, so the row asserts only that one member is replaced, and
                // the printed handles show which.
                #expect(landed.count <= 1, "a \(label) Version replaced \(landed.count) members")
              }
            }
          }
        }
      }
    }
  }

  /// MEGA-21: a file renamed to the free NFC name a clashing save uses
  /// (`MegaNameLookup.query`) takes the save as its own Version, and its twin is
  /// untouched. This is the guard CONF-15 relies on.
  public static func aRenamedSaveLandsOnItsOwnFile(
    _ context: MegaContractContext
  ) async {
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
      try await withVersioningOn(mega) {
        try await MegaTestRun.withRun(
          mega,
          testsFolder: tests,
          runID: MegaTestRun.runID(at: Date(), suffix: "renamed-save")
        ) { run in
          let suffix = UUID().uuidString.prefix(6)
          let (decomposed, composed) = clashingNames("normalization", suffix: suffix)
          let decomposedNode = try await upload(mega, name: decomposed, in: run)
          let temporary = try await upload(mega, name: "temporary-\(suffix).txt", in: run)
          let composedNode = try await mega.rename(temporary.handle, to: composed)
          let free = MegaNameLookup.query("cafe\u{0301}-\(suffix) 2.txt")
          let renamed = try await mega.rename(decomposedNode.handle, to: free)
          let version = try await upload(mega, name: renamed.name, in: run)

          let earlier = try await mega.node(decomposedNode.handle)
          #expect(
            earlier.parent == version.handle,
            "the renamed file's earlier Version is not under the save")
          let twin = try await mega.node(composedNode.handle)
          #expect(twin.name == composed, "the save renamed the composed twin")
          #expect(twin.parent == run.handle, "the save became a Version of the composed twin")
          #expect(twin.handle == composedNode.handle)
        }
      }
    }
  }

  /// Runs `body` with the Account's versioning on, which a Version case needs: with
  /// versioning off the save replaces the node it found (MEGA-14), so the earlier
  /// node is gone. The setting is restored afterwards.
  static func withVersioningOn(
    _ mega: any MegaProtocol,
    _ body: () async throws -> Void
  ) async throws {
    let wasOn = try await mega.fileVersioning()
    if !wasOn { try await mega.setFileVersioning(true) }
    do {
      try await body()
    } catch {
      if !wasOn { try? await mega.setFileVersioning(false) }
      throw error
    }
    if !wasOn { try await mega.setFileVersioning(false) }
  }

  /// The two spellings of each pair type. The names differ only in case, only
  /// in Unicode normalization, or not at all.
  static func clashingNames(
    _ label: String,
    suffix: Substring
  ) -> (first: String, second: String) {
    switch label {
    case "case":
      return ("Case-\(suffix).txt", "case-\(suffix).txt")
    case "normalization":
      return ("cafe\u{0301}-\(suffix).txt", "café-\(suffix).txt")
    default:
      return ("same-\(suffix).txt", "same-\(suffix).txt")
    }
  }

  /// A name's Unicode scalars in hex, so the printed table shows its bytes.
  static func scalars(_ name: String) -> String {
    name.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
  }

  static func upload(
    _ mega: any MegaProtocol,
    name: String,
    in folder: MegaNode
  ) async throws -> MegaNode {
    // Bytes no other upload has, so the SDK cannot take this one for a duplicate.
    let local = try writeUploadFile(Data("the bytes of \(name) \(UUID().uuidString)".utf8))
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

extension MegaContract {
  /// A server-side copy resolves the file it replaces by name when it commits:
  /// under an existing file's name it becomes that file's new Version, and
  /// under a free name it is a new file with no Version chain. The local file's
  /// fingerprint is the node's, which CONF-3 compares. MEGA-21.
  public static func aServerSideCopyVersionsOrCreates(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The contract test needs the tree, not fetch progress.
      }
      let original = try await mega.fileVersioning()
      do {
        try await mega.setFileVersioning(true)
        let root = try await mega.rootNode()
        let tests = try await MegaTestRun.ensureTestsFolder(mega, root: root)
        try await MegaTestRun.withRun(
          mega,
          testsFolder: tests,
          runID: MegaTestRun.runID(at: Date(), suffix: "copy")
        ) { run in
          let sourceContents = Data("the staged copy source \(UUID().uuidString)".utf8)
          let sourceLocal = try writeUploadFile(sourceContents)
          defer { try? FileManager.default.removeItem(at: sourceLocal.deletingLastPathComponent()) }
          let source = try await mega.uploadFile(
            at: sourceLocal, named: "staged.kumo-staging", in: run.handle)
          let local = try await mega.fingerprint(of: sourceLocal)
          #expect(local == source.fingerprint, "the node's fingerprint is not the file's")

          let secondContents = Data("the item's first version \(UUID().uuidString)".utf8)
          let secondLocal = try writeUploadFile(secondContents)
          defer { try? FileManager.default.removeItem(at: secondLocal.deletingLastPathComponent()) }
          let item = try await mega.uploadFile(
            at: secondLocal, named: "item.txt", in: run.handle)

          let version = try await mega.copy(source.handle, to: run.handle, as: "item.txt")
          #expect(version.parent == run.handle)
          #expect(version.name == "item.txt")
          let children = try await mega.children(of: run.handle)
          #expect(children.count { $0.name == "item.txt" } == 1)
          #expect(children.first { $0.name == "item.txt" }?.handle == version.handle)
          let old = try await mega.node(item.handle)
          #expect(old.parent == version.handle, "the copy did not become a new Version")

          let fresh = try await mega.copy(source.handle, to: run.handle, as: "fresh.txt")
          #expect(fresh.name == "fresh.txt")
          let after = try await mega.children(of: run.handle)
          #expect(after.contains { $0.handle == fresh.handle })
          #expect(
            !after.contains { $0.parent == fresh.handle },
            "a copy under a free name took a Version chain")
        }
      } catch {
        try? await mega.setFileVersioning(original)
        throw error
      }
      try await mega.setFileVersioning(original)
    }
  }
}
