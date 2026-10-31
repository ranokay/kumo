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
      if account.nodes.values.contains(where: { $0.parent == parent && $0.name == name }) {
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

  func uploadFile(
    at url: URL,
    named name: String,
    in parent: MegaHandle,
    token: String
  ) throws -> MegaNode {
    let contents = try Data(contentsOf: url)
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
      if account.nodes.values.contains(where: { $0.parent == parent && $0.name == name }) {
        throw MegaError.alreadyExists(name)
      }
      let node = Self.makeNode(
        kind: .file,
        parent: parent,
        name: name,
        size: Int64(contents.count),
        contents: contents,
        account: &account
      )
      state.accounts[email] = account
      return (node, email)
    }
    emit(MegaNodeChangeBatch(changes: [MegaNodeChange(node: node, isRemoved: false)]), from: email)
    return node
  }

  func rename(_ handle: MegaHandle, to name: String, token: String) throws -> MegaNode {
    let (node, email) = try state.withLock { state -> (MegaNode, String) in
      guard let email = state.sessions[token], var account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      guard let existing = account.nodes[handle] else {
        throw MegaError.nodeNotFound(handle)
      }
      if account.nodes.values.contains(where: {
        $0.handle != handle && $0.parent == existing.parent && $0.name == name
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

  func move(_ handle: MegaHandle, to parent: MegaHandle, token: String) throws -> MegaNode {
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
      if account.nodes.values.contains(where: {
        $0.handle != handle && $0.parent == parent && $0.name == existing.name
      }) {
        throw MegaError.alreadyExists(existing.name)
      }
      let moved = Self.copy(existing, name: existing.name, parent: parent)
      account.nodes[handle] = moved
      state.accounts[email] = account
      return (moved, email)
    }
    emit(MegaNodeChangeBatch(changes: [MegaNodeChange(node: node, isRemoved: false)]), from: email)
    return node
  }

  func remove(_ handle: MegaHandle, token: String) throws {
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
