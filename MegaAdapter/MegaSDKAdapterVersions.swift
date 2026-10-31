extension MegaSDKAdapter {
  public func fileVersioning() async throws -> Bool {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
      client.fileVersionsOption { enabled, failure in
        if let failure {
          // MEGA reports API_ENOENT when the option was never stored, and
          // versioning is on by default (`include/megaapi.h:22236`).
          if failure.code == MegaAPIError.notFound {
            continuation.resume(returning: true)
          } else {
            continuation.resume(throwing: Self.generalError(failure))
          }
          return
        }
        continuation.resume(returning: enabled)
      }
    }
  }

  public func setFileVersioning(_ enabled: Bool) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      client.setFileVersionsOption(enabled) { failure in
        if let failure {
          continuation.resume(throwing: Self.generalError(failure))
        } else {
          continuation.resume()
        }
      }
    }
  }
}
