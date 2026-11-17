import Foundation
import KumoLogic

/// The fake MEGA's Sessions: signing in, resuming and logging out. One server
/// holds them, so a Session minted on one client resumes on another, as it does
/// on MEGA. Test data only; no app or extension links this target.
extension FakeMegaServer {
  func signIn(email: String, password: String, code: String?) throws -> MegaSession {
    let trimmedCode = code?.trimmingCharacters(in: .whitespacesAndNewlines)
    let sentCode = (trimmedCode?.isEmpty ?? true) ? nil : trimmedCode
    return try state.withLock { state in
      guard let account = state.accounts[email], account.password == password else {
        throw MegaError.invalidCredentials
      }
      // MEGA checks the password first and asks for the code only once it is
      // right (`include/megaapi.h:12997-13014`). A blank code is no code, as
      // the adapter sends it.
      if let wanted = account.twoFactorCode {
        guard let sentCode else { throw MegaError.twoFactorRequired }
        guard sentCode == wanted else { throw MegaError.twoFactorCodeIncorrect }
      }
      let token = UUID().uuidString
      state.sessions[token] = email
      return MegaSession(token: token, account: Self.account(email: email, account: account))
    }
  }

  func resume(token: String) throws -> MegaAccount {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      return Self.account(email: email, account: account)
    }
  }

  @discardableResult
  func logout(token: String) -> Bool {
    state.withLock { state in
      state.sessions.removeValue(forKey: token) != nil
    }
  }

  /// A server read of the whole tree, authorized by the Session token.
  func nodes(token: String) throws -> [MegaNode] {
    try state.withLock { state in
      guard let email = state.sessions[token], let account = state.accounts[email] else {
        throw MegaError.sessionExpired
      }
      return Array(account.nodes.values)
    }
  }
}
