#if KUMO_DEBUG
  import Foundation
  import KumoLogic

  /// The file operations Kumo Dev's debug socket drives in Finder's folder, so
  /// live scenarios exercise the calls Finder makes on the user's behalf.
  extension AccountService {
    /// Renames, moves, trashes, removes, restores or deletes from the Trash one
    /// item in the Drive's user-visible folder.
    func changeItem(
      email: String,
      operation: String,
      path: String,
      destination: String?
    ) async throws {
      guard let root = await driveRoot(email: email) else {
        throw AccountServiceError.noDrive(email)
      }
      let access = root.startAccessingSecurityScopedResource()
      defer {
        if access { root.stopAccessingSecurityScopedResource() }
      }
      switch operation {
      case "rename":
        try rename(root, path, to: destination)
      case "move":
        try move(root, path, to: destination)
      case "trash":
        try trash(root, path)
      case "remove":
        try remove(root, path)
      case "trashRemove":
        try await removeFromTrash(email, name: path)
      case "restore":
        try await restore(email, root, name: path, to: destination)
      default:
        throw AccountServiceError.noAccount("unknown file operation \(operation)")
      }
    }

    private func driveRoot(email: String) async -> URL? {
      guard let record = accounts().first(where: { $0.email == email }) else { return nil }
      return await fileProvider.userVisibleRootURL(identifier: record.domainIdentifier)
    }

    private func rename(_ root: URL, _ path: String, to name: String?) throws {
      guard let name, !name.isEmpty else {
        throw AccountServiceError.noAccount("a rename needs a name")
      }
      let source = Self.url(in: root, path: path)
      try moveItem(
        from: source,
        to: source.deletingLastPathComponent().appendingPathComponent(name)
      )
    }

    private func move(_ root: URL, _ path: String, to destination: String?) throws {
      guard let destination else {
        throw AccountServiceError.noAccount("a move needs a destination")
      }
      try moveItem(from: Self.url(in: root, path: path), to: Self.url(in: root, path: destination))
    }

    private func trash(_ root: URL, _ path: String) throws {
      let source = Self.url(in: root, path: path)
      try coordinate(writing: source, options: .forMoving) { _ in
        _ = try FileManager.default.trashItem(at: source, resultingItemURL: nil)
      }
    }

    private func remove(_ root: URL, _ path: String) throws {
      let source = Self.url(in: root, path: path)
      try coordinate(writing: source, options: .forDeleting) { _ in
        try FileManager.default.removeItem(at: source)
      }
    }

    private func removeFromTrash(_ email: String, name: String) async throws {
      guard let trash = await trashFolder(email) else {
        throw AccountServiceError.noDrive(email)
      }
      let target = trash.appendingPathComponent(name)
      try coordinate(writing: target, options: .forDeleting) { _ in
        try FileManager.default.removeItem(at: target)
      }
    }

    private func restore(
      _ email: String,
      _ root: URL,
      name: String,
      to destination: String?
    ) async throws {
      guard let destination, let trash = await trashFolder(email) else {
        throw AccountServiceError.noAccount("a restore needs a destination")
      }
      let source = trash.appendingPathComponent(name)
      try moveItem(from: source, to: Self.url(in: root, path: destination))
    }

    private func trashFolder(_ email: String) async -> URL? {
      guard let record = accounts().first(where: { $0.email == email }) else { return nil }
      return await fileProvider.trashURL(identifier: record.domainIdentifier)
    }

    private func moveItem(from source: URL, to target: URL) throws {
      try coordinate(writing: source, options: .forMoving) { _ in
        try FileManager.default.moveItem(at: source, to: target)
      }
    }

    private func coordinate(
      writing url: URL,
      options: NSFileCoordinator.WritingOptions,
      _ body: (URL) throws -> Void
    ) throws {
      var coordinationError: NSError?
      var writeError: (any Error)?
      NSFileCoordinator().coordinate(
        writingItemAt: url, options: options, error: &coordinationError
      ) { coordinated in
        do {
          try body(coordinated)
        } catch {
          writeError = error
        }
      }
      if let coordinationError { throw coordinationError }
      if let writeError { throw writeError }
    }

    private static func url(in root: URL, path: String) -> URL {
      var url = root
      for component in path.split(separator: "/", omittingEmptySubsequences: true) {
        url.appendPathComponent(String(component))
      }
      return url
    }
  }
#endif
