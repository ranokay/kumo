import Foundation

extension AccountEngine {
  func cloudDriveNodes(
    _ mega: any MegaProtocol,
    root: MegaHandle
  ) async throws -> [MegaNode] {
    var nodes: [MegaNode] = []
    var folders: [MegaHandle] = [root]
    var seen: Set<MegaHandle> = [root]

    while let folder = folders.popLast() {
      for child in try await mega.children(of: folder) {
        guard child.handle != root, seen.insert(child.handle).inserted else { continue }
        nodes.append(child)
        if child.kind == .folder {
          folders.append(child.handle)
        }
      }
    }
    return nodes
  }

  func discardStore(for domainIdentifier: String) {
    let url = storeURL(for: domainIdentifier)
    for suffix in ["", "-wal", "-shm"] {
      try? FileManager.default.removeItem(
        at: URL(fileURLWithPath: url.path + suffix)
      )
    }
  }
}
