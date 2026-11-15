import Foundation
import Testing

@testable import KumoLogic

/// ADR-0012's one error per failure, including the unknown-error limit.
@Suite("Transfer failure mapping")
struct TransferFailureTests {
  @Test("TRANSFER-2: each known error keeps its own File Provider code")
  func knownErrorsKeepTheirCodes() {
    #expect(code(for: UploadFailure.serverUnreachable) == .serverUnreachable)
    #expect(code(for: UploadFailure.busy) == .serverUnreachable)
    #expect(code(for: UploadFailure.superseded) == .serverUnreachable)
    #expect(code(for: UploadFailure.trashUnavailable) == .serverUnreachable)
    #expect(code(for: UploadFailure.notSignedIn) == .notAuthenticated)
    #expect(code(for: MegaError.sessionExpired) == .notAuthenticated)
    #expect(code(for: UploadFailure.directoryNotEmpty) == .directoryNotEmpty)
    #expect(code(for: UploadFailure.noSuchItem) == .noSuchItem)
    #expect(code(for: MegaError.nodeNotFound(MegaHandle(1))) == .noSuchItem)
    #expect(code(for: MegaError.mega(code: -17, message: "over quota")) == .insufficientQuota)
  }

  @Test("TRANSFER-2: a final error carries Kumo's reason")
  func finalErrorsCarryTheirReason() {
    #expect(
      mapping(for: MegaError.mega(code: -2, message: "bad arguments")).code
        == .cannotSynchronize)
    #expect(
      mapping(for: MegaError.mega(code: -14, message: "crypto error")).code
        == .cannotSynchronize)
    #expect(
      mapping(for: MegaError.mega(code: -21, message: "could not read the file")).code
        == .cannotSynchronize)
    // The adapter's local fingerprint failure uses the same code as API_EARGS,
    // and an unreadable file is final either way.
    #expect(
      mapping(for: MegaError.mega(code: -2, message: "MEGA could not fingerprint the file")).code
        == .cannotSynchronize)
    #expect(code(for: UploadFailure.invalidStagingPath) == .cannotSynchronize)
    #expect(
      code(for: CocoaError(.fileReadNoPermission)) == .cannotSynchronize)
    #expect(
      code(for: CocoaError(.fileReadNoSuchFile)) == .cannotSynchronize)
  }

  @Test("TRANSFER-2: API_EAGAIN is transient however often it repeats")
  func aBorderlineErrorIsNeverFinal() {
    let error = MegaError.mega(code: -3, message: "request failed, retry with backoff")
    for previous in 0...10 {
      let result = TransferFailure.mapping(for: error, previousUnknown: previous)
      #expect(
        result.code == .serverUnreachable,
        "API_EAGAIN became \(result.code) after \(previous) failures")
      #expect(result.kind == .known, "API_EAGAIN counted as an unknown failure")
      #expect(result.consecutiveUnknown == 0, "API_EAGAIN left a count behind")
    }
  }

  @Test("TRANSFER-2: an unknown error is final on its fifth failure in a row")
  func anUnknownErrorBecomesFinalOnTheFifthFailure() {
    let error = MegaError.mega(code: -5, message: "rate limited")
    for previous in 0..<4 {
      let result = TransferFailure.mapping(for: error, previousUnknown: previous)
      #expect(result.code == .serverUnreachable, "failure \(previous + 1) was final too soon")
      #expect(result.kind == .unknown)
      #expect(result.consecutiveUnknown == previous + 1)
    }
    let fifth = TransferFailure.mapping(for: error, previousUnknown: 4)
    #expect(fifth.code == .cannotSynchronize)
    #expect(fifth.kind == .final)
    #expect(fifth.consecutiveUnknown == 5)
    #expect(fifth.reason.contains("rate limited"))
  }

  @Test("TRANSFER-2: a known failure resets the unknown count")
  func aKnownFailureResetsTheCount() {
    let known = TransferFailure.mapping(for: UploadFailure.serverUnreachable, previousUnknown: 4)
    #expect(known.consecutiveUnknown == 0)

    // Four unknown failures, then a known one, then four more: the second run
    // starts from zero, so none of them is final.
    let unknown = MegaError.mega(code: -5, message: "rate limited")
    var count = 0
    for _ in 0..<4 {
      let result = TransferFailure.mapping(for: unknown, previousUnknown: count)
      #expect(result.code == .serverUnreachable)
      count = result.consecutiveUnknown
    }
    let knownFailure = TransferFailure.mapping(
      for: UploadFailure.serverUnreachable, previousUnknown: count)
    #expect(knownFailure.consecutiveUnknown == 0)
    for _ in 0..<4 {
      let result = TransferFailure.mapping(
        for: unknown, previousUnknown: knownFailure.consecutiveUnknown)
      #expect(result.code == .serverUnreachable)
    }
  }

  @Test("TRANSFER-2: six or more serverUnreachable failures stay serverUnreachable")
  func aKnownCodeNeverBecomesFinal() {
    var count = 0
    for _ in 0..<10 {
      let result = TransferFailure.mapping(
        for: UploadFailure.serverUnreachable, previousUnknown: count)
      #expect(result.code == .serverUnreachable)
      #expect(result.kind == .known)
      #expect(result.consecutiveUnknown == 0)
      count = result.consecutiveUnknown
    }
  }

  @Test("TRANSFER-2: an older final record does not answer a fresh transient failure")
  func anOlderFinalRecordDoesNotAnswerAFreshFailure() {
    let id = UUID()
    let item = ItemIdentifier(rawValue: 0x1234)
    let old = FailedCall(
      identifier: item,
      name: "budget.csv",
      reason: "the previous call's reason",
      code: .cannotSynchronize,
      failedAt: Date(timeIntervalSince1970: 1_700_000_000),
      consecutiveUnknown: 5,
      cancelled: false,
      stamp: nil
    )
    let freshTransient = ExtensionRequestRouter.uploadFailure(
      id: id,
      error: UploadFailure.serverUnreachable,
      record: old,
      recordIsFresh: false
    )
    #expect(
      freshTransient
        == .uploadFailure(
          id: id,
          reason: String(describing: UploadFailure.serverUnreachable),
          code: .serverUnreachable
        )
    )

    // A record this call wrote (the fifth unknown failure) does answer it.
    let freshFinal = FailedCall(
      identifier: item,
      name: "budget.csv",
      reason: "rate limited",
      code: .cannotSynchronize,
      failedAt: Date(timeIntervalSince1970: 1_800_000_000),
      consecutiveUnknown: 5,
      cancelled: false,
      stamp: nil
    )
    let freshAnswer = ExtensionRequestRouter.uploadFailure(
      id: id,
      error: MegaError.mega(code: -5, message: "rate limited"),
      record: freshFinal,
      recordIsFresh: true
    )
    #expect(
      freshAnswer
        == .uploadFailure(id: id, reason: "rate limited", code: .cannotSynchronize)
    )
  }

  @Test("TRANSFER-4: a cancelled upload is final with its own reason")
  func aCancelledUploadCarriesItsReason() {
    let result = TransferFailure.mapping(for: UploadFailure.cancelledByUser)
    #expect(result.code == .cannotSynchronize)
    #expect(result.kind == .final)
    #expect(result.cancelled)
    #expect(result.reason == "Upload cancelled")
  }

  private func code(for error: any Error) -> SocketUploadFailureCode {
    TransferFailure.mapping(for: error).code
  }

  private func mapping(for error: any Error) -> TransferFailureMapping {
    TransferFailure.mapping(for: error)
  }
}
