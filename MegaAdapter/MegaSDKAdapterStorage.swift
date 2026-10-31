import KumoLogic

extension MegaSDKAdapter {
  public func accountDetails() async throws -> MegaAccountDetails {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaAccountDetails, Error>) in
      client.accountDetails { details, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let details else {
          continuation.resume(throwing: MegaError.missingAccountDetails)
          return
        }
        continuation.resume(returning: Self.accountDetails(details))
      }
    }
  }

  public func storageState() async throws -> MegaStorageState {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaStorageState, Error>) in
      client.storageState { state, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        continuation.resume(returning: Self.storageState(state))
      }
    }
  }

  public func storageStateChanges() -> AsyncStream<MegaStorageState> {
    storageChanges
  }

  /// The user agent of this adapter's current session, as MEGA's session list
  /// reports it. Used by the SDK suite to prove ADR-0010's string.
  public func currentSessionUserAgent() async throws -> String {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<String, Error>) in
      client.currentSessionUserAgent { userAgent, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let userAgent else {
          continuation.resume(throwing: MegaError.missingUserAgent)
          return
        }
        continuation.resume(returning: userAgent)
      }
    }
  }
}
