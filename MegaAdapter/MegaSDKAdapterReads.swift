import KumoLogic

extension MegaSDKAdapter {
  public func account() async throws -> MegaAccount {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<MegaAccount, Error>) in
      client.account { account, failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
          return
        }
        guard let account else {
          continuation.resume(throwing: MegaError.notSignedIn)
          return
        }
        continuation.resume(returning: Self.account(account))
      }
    }
  }

}
