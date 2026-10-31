import Foundation
import KumoLogic

/// Node construction for the fake's tree, shared by its write operations.
extension FakeMegaServer {
  // The field list mirrors MegaNode's initializer.
  // swiftlint:disable:next function_parameter_count
  static func makeNode(
    kind: MegaNodeKind,
    parent: MegaHandle,
    name: String,
    size: Int64?,
    contents: Data?,
    account: inout Account
  ) -> MegaNode {
    var handle = account.nextHandle
    while handle == account.userHandle.rawValue || account.nodes[MegaHandle(handle)] != nil {
      handle += 1
    }
    account.nextHandle = handle + 1
    let now = Date()
    let node = MegaNode(
      handle: MegaHandle(handle),
      parent: parent,
      name: name,
      kind: kind,
      size: kind == .folder ? nil : size,
      creationDate: now,
      modificationDate: kind == .folder ? nil : now,
      fingerprint: nil
    )
    account.nodes[node.handle] = node
    if let contents {
      account.contents[node.handle] = contents
    }
    return node
  }

  static func copy(
    _ node: MegaNode,
    name: String,
    parent: MegaHandle?
  ) -> MegaNode {
    MegaNode(
      handle: node.handle,
      parent: parent,
      name: name,
      kind: node.kind,
      size: node.size,
      creationDate: node.creationDate,
      modificationDate: node.modificationDate,
      fingerprint: node.fingerprint
    )
  }

  static func account(email: String, account: Account) -> MegaAccount {
    MegaAccount(userHandle: account.userHandle, email: email)
  }
}
