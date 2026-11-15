import Foundation
import KumoLogic

/// The fake's mutating operations: each changes the tree, then emits the same
/// change batch shape MEGA uses.
extension FakeMegaServer {
  func createFolder(named name: String, in parent: MegaHandle, token: String) throws -> MegaNode {
    let (node, email) = try state.withLock { state -> (MegaNode, String) in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let parentNode = account.nodes[parent] else {
        throw MegaError.nodeNotFound(parent)
      }
      guard parentNode.kind == .folder else {
        throw MegaError.nodeNotFound(parent)
      }
      if account.nodes.values.contains(where: {
        $0.parent == parent && Self.sameName($0.name, name)
      }) {
        throw MegaError.alreadyExists(name)
      }
      let node = Self.makeNode(
        kind: .folder,
        parent: parent,
        name: name,
        size: nil,
        contents: nil,
        account: &account
      )
      state.accounts[email] = account
      return (node, email)
    }
    emit(MegaNodeChangeBatch(changes: [MegaNodeChange(node: node, isRemoved: false)]), from: email)
    return node
  }

  private struct PreparedUpload {
    let node: MegaNode
    /// The changes the replaced node and the Versions it already held produce.
    let oldChanges: [MegaNodeChange]
    let email: String
    let split: Bool
    let newFirst: Bool
  }

  func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    token: String
  ) throws -> MegaNode {
    let contents = try Data(contentsOf: url)
    let prepared = try state.withLock { state in
      try prepareUpload(contents: contents, name: name, parent: parent, token: token, state: &state)
    }
    emitUpload(prepared)
    return prepared.node
  }

  /// Copies a file on the server. The SDK resolves the file the copy replaces
  /// by name when it commits (`getovnode`), so a copy under an existing file's
  /// name becomes its new Version and a copy under a free name is a new file.
  func copyFile(
    _ handle: MegaHandle,
    to parent: MegaHandle,
    named name: String,
    token: String
  ) async throws -> MegaNode {
    uploads.recordCopy(source: handle)
    await uploads.waitIfCopyHeld()
    let prepared = try state.withLock { state -> PreparedUpload in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      if let failure = state.failNextCopy {
        state.failNextCopy = nil
        throw failure
      }
      guard let source = account.nodes[handle], source.kind == .file else {
        throw MegaError.nodeNotFound(handle)
      }
      guard let parentNode = account.nodes[parent], parentNode.kind == .folder else {
        throw MegaError.nodeNotFound(parent)
      }
      if account.nodes.values.contains(where: {
        $0.parent == parent && Self.sameName($0.name, name) && $0.kind == .folder
      }) {
        throw MegaError.alreadyExists(name)
      }
      let existing = account.nodes.values.first {
        $0.parent == parent && $0.kind == .file && MegaNameLookup.hits($0.name, for: name)
      }
      // A copy keeps the source's bytes, dates and fingerprint, as MEGA's
      // server does. The new node's handle is its own.
      let node = Self.makeNode(
        kind: .file,
        parent: parent,
        name: name,
        size: source.size,
        contents: account.contents[handle],
        account: &account
      )
      let copied = MegaNode(
        handle: node.handle,
        parent: parent,
        name: name,
        kind: .file,
        size: source.size,
        creationDate: node.creationDate,
        modificationDate: source.modificationDate,
        fingerprint: source.fingerprint
      )
      account.nodes[copied.handle] = copied
      let oldChanges = applyVersioning(existing: existing, node: copied, account: &account)
      state.accounts[email] = account
      return PreparedUpload(
        node: copied,
        oldChanges: oldChanges,
        email: email,
        split: account.splitsVersionChanges,
        newFirst: account.deliversNewVersionFirst
      )
    }
    emitUpload(prepared)
    return prepared.node
  }

  /// Gives a test the node an SDK-resumed upload produced without going
  /// through `FakeMega.uploadFile`, which would join the resumed transfer.
  public func createNodeForResumedUpload(
    path: URL,
    name: String,
    in parent: MegaHandle
  ) throws -> MegaNode {
    let contents = try Data(contentsOf: path)
    let token = state.withLock { $0.sessions.keys.first }
    guard let token else {
      throw MegaError.sessionExpired
    }
    let prepared = try state.withLock { state in
      try prepareUpload(
        contents: contents, name: name, parent: parent, token: token, state: &state)
    }
    emitUpload(prepared)
    return prepared.node
  }

  private func prepareUpload(
    contents: Data,
    name: String,
    parent: MegaHandle,
    token: String,
    state: inout State
  ) throws -> PreparedUpload {
    guard let email = state.sessions[token], var account = state.accounts[email] else {
      throw MegaError.sessionExpired
    }
    guard let parentNode = account.nodes[parent], parentNode.kind == .folder else {
      throw MegaError.nodeNotFound(parent)
    }
    if account.nodes.values.contains(where: {
      $0.parent == parent && Self.sameName($0.name, name) && $0.kind == .folder
    }) {
      throw MegaError.alreadyExists(name)
    }
    // The SDK finds the file a Version replaces with its name's NFC lookup, not
    // by the Mac's rule (`MegaNameLookup`).
    let existing = account.nodes.values.first {
      $0.parent == parent && $0.kind == .file && MegaNameLookup.hits($0.name, for: name)
    }
    let node = Self.makeNode(
      kind: .file,
      parent: parent,
      name: name,
      size: Int64(contents.count),
      contents: contents,
      account: &account
    )
    let oldChanges = applyVersioning(existing: existing, node: node, account: &account)
    if parent == account.rubbishHandle {
      account.rubbishBin.insert(node.handle)
    }
    state.accounts[email] = account
    return PreparedUpload(
      node: node,
      oldChanges: oldChanges,
      email: email,
      split: account.splitsVersionChanges,
      newFirst: account.deliversNewVersionFirst
    )
  }

  /// MEGA re-parents the replaced node under the new file when versioning is on.
  /// With versioning off the replaced node goes, and the Versions it already
  /// held move under the new file, so a file that had a chain still lists them
  /// (`docs/research/mega-node-handles.md`).
  private func applyVersioning(
    existing: MegaNode?,
    node: MegaNode,
    account: inout Account
  ) -> [MegaNodeChange] {
    guard let existing else { return [] }
    if account.versioningEnabled {
      let old = Self.copy(existing, name: existing.name, parent: node.handle)
      account.nodes[existing.handle] = old
      return [MegaNodeChange(node: old, isRemoved: false)]
    }
    let older = account.nodes.values
      .filter { $0.kind == .file && $0.parent == existing.handle }
      .sorted { $0.handle < $1.handle }
    account.nodes.removeValue(forKey: existing.handle)
    account.contents.removeValue(forKey: existing.handle)
    var changes = [MegaNodeChange(node: existing, isRemoved: true)]
    for version in older {
      let moved = Self.copy(version, name: version.name, parent: node.handle)
      account.nodes[version.handle] = moved
      changes.append(MegaNodeChange(node: moved, isRemoved: false))
    }
    return changes
  }

  private func emitUpload(_ prepared: PreparedUpload) {
    let newChange = MegaNodeChange(node: prepared.node, isRemoved: false)
    guard !prepared.oldChanges.isEmpty else {
      emit(MegaNodeChangeBatch(changes: [newChange]), from: prepared.email)
      return
    }
    if prepared.split {
      let batches =
        prepared.newFirst
        ? [[newChange], prepared.oldChanges]
        : [prepared.oldChanges, [newChange]]
      for changes in batches {
        emit(MegaNodeChangeBatch(changes: changes), from: prepared.email)
      }
    } else {
      emit(
        MegaNodeChangeBatch(changes: prepared.oldChanges + [newChange]),
        from: prepared.email)
    }
  }

  func rename(_ handle: MegaHandle, to name: String, token: String) async throws -> MegaNode {
    let currentName = try nameOf(handle, token: token)
    await edits.waitIfHeld(.rename, named: currentName)
    let (node, email) = try state.withLock { state -> (MegaNode, String) in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let existing = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      if account.nodes.values.contains(where: {
        $0.handle != handle && $0.parent == existing.parent && Self.sameName($0.name, name)
      }) {
        throw MegaError.alreadyExists(name)
      }
      let renamed = Self.copy(existing, name: name, parent: existing.parent)
      account.nodes[handle] = renamed
      state.accounts[email] = account
      return (renamed, email)
    }
    emit(MegaNodeChangeBatch(changes: [MegaNodeChange(node: node, isRemoved: false)]), from: email)
    return node
  }

  func move(_ handle: MegaHandle, to parent: MegaHandle, token: String) async throws -> MegaNode {
    let currentName = try nameOf(handle, token: token)
    await edits.waitIfHeld(.move, named: currentName)
    let (node, email) = try state.withLock { state -> (MegaNode, String) in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let existing = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      guard let parentNode = account.nodes[parent], parentNode.kind == .folder else {
        throw MegaError.nodeNotFound(parent)
      }
      if existing.kind == .folder {
        var ancestor: MegaHandle? = parent
        while let current = ancestor {
          if current == handle {
            throw MegaError.nodeNotFound(parent)
          }
          ancestor = account.nodes[current]?.parent
        }
      }
      // The Rubbish Bin accepts another item with a name it already holds:
      // moving there never merges two items (ADR-0005, MOVE-2).
      if parent != account.rubbishHandle,
        account.nodes.values.contains(where: {
          $0.handle != handle && $0.parent == parent && Self.sameName($0.name, existing.name)
        })
      {
        throw MegaError.alreadyExists(existing.name)
      }
      let moved = Self.copy(existing, name: existing.name, parent: parent)
      account.nodes[handle] = moved
      // Moving into the Rubbish Bin adds `rr`; moving out removes it. The fake
      // keeps the same set the change feed's parent already tells apart.
      if parent == account.rubbishHandle {
        account.rubbishBin.insert(handle)
      } else {
        account.rubbishBin.remove(handle)
      }
      state.accounts[email] = account
      return (moved, email)
    }
    emit(MegaNodeChangeBatch(changes: [MegaNodeChange(node: node, isRemoved: false)]), from: email)
    return node
  }

  private func nameOf(_ handle: MegaHandle, token: String) throws -> String {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let node = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      return node.name
    }
  }

  func remove(_ handle: MegaHandle, token: String) async throws {
    let currentName = try nameOf(handle, token: token)
    await edits.waitIfHeld(.remove, named: currentName)
    let (removed, email) = try state.withLock { state -> ([MegaNode], String) in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard account.nodes[handle] != nil else {
        throw MegaError.nodeNotFound(handle)
      }
      var removedHandles: Set<MegaHandle> = [handle]
      var pending: [MegaHandle] = [handle]
      while let next = pending.popLast() {
        for node in account.nodes.values
        where node.parent == next
          && !removedHandles.contains(node.handle)
        {
          removedHandles.insert(node.handle)
          pending.append(node.handle)
        }
      }
      let removed = removedHandles.compactMap { account.nodes[$0] }
      for nodeHandle in removedHandles {
        account.nodes.removeValue(forKey: nodeHandle)
        account.contents.removeValue(forKey: nodeHandle)
        account.rubbishBin.remove(nodeHandle)
      }
      state.accounts[email] = account
      return (removed, email)
    }
    emit(
      MegaNodeChangeBatch(
        changes: removed.map { MegaNodeChange(node: $0, isRemoved: true) }
      ),
      from: email
    )
  }

}

extension FakeMegaServer {
  /// MEGA compares names as UTF-8 bytes, so `café` and `cafe\u{0301}` are two
  /// names. Swift's `String ==` compares them canonically and would merge them.
  static func sameName(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
  }
}
