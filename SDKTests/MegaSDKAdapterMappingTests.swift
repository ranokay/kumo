import KumoLogic
import Testing

/// One row of the adapter's sign-in mapping table
/// (`docs/research/mega-two-factor.md`).
struct SignInMappingRow: Sendable, CustomTestStringConvertible {
  let code: Int
  let sentCode: Bool
  let expected: MegaError

  var testDescription: String {
    "MEGA \(code) \(sentCode ? "after a code" : "without a code")"
  }
}

/// The answers MEGA gives a sign-in, by name and number (`include/megaapi.h`'s
/// `ErrorCodes`, lines 9222-9261).
private let signInMappingRows: [SignInMappingRow] = [
  // API_EMFAREQUIRED: no code sent means the Account needs one; with a code,
  // MEGA refusing it is the same answer.
  SignInMappingRow(code: -26, sentCode: false, expected: .twoFactorRequired),
  SignInMappingRow(code: -26, sentCode: true, expected: .twoFactorCodeIncorrect),
  // API_EFAILED and API_EEXPIRED after a two-factor login are a refused code.
  SignInMappingRow(code: -5, sentCode: true, expected: .twoFactorCodeIncorrect),
  SignInMappingRow(
    code: -5, sentCode: false, expected: .mega(code: -5, message: "MEGA said -5")),
  SignInMappingRow(code: -8, sentCode: true, expected: .twoFactorCodeIncorrect),
  SignInMappingRow(
    code: -8, sentCode: false, expected: .mega(code: -8, message: "MEGA said -8")),
  // API_ENOENT is the wrong email or password the multiFactorAuthLogin doc
  // names, with or without a code.
  SignInMappingRow(code: -9, sentCode: false, expected: .invalidCredentials),
  SignInMappingRow(code: -9, sentCode: true, expected: .invalidCredentials),
  // API_EARGS, API_EACCESS and API_EKEY keep the mapping they had.
  SignInMappingRow(
    code: -2, sentCode: false, expected: .mega(code: -2, message: "MEGA said -2")),
  SignInMappingRow(
    code: -2, sentCode: true, expected: .mega(code: -2, message: "MEGA said -2")),
  SignInMappingRow(
    code: -11, sentCode: false, expected: .mega(code: -11, message: "MEGA said -11")),
  SignInMappingRow(
    code: -11, sentCode: true, expected: .mega(code: -11, message: "MEGA said -11")),
  SignInMappingRow(code: -14, sentCode: false, expected: .invalidCredentials),
  SignInMappingRow(code: -14, sentCode: true, expected: .invalidCredentials),
  // API_ESID.
  SignInMappingRow(code: -15, sentCode: false, expected: .sessionExpired),
  SignInMappingRow(code: -15, sentCode: true, expected: .sessionExpired),
]

/// The adapter's sign-in mapping, one row per MEGA answer. Pure functions, so
/// this needs no Account and no connection.
@Suite("SDK adapter sign-in mapping")
struct MegaSDKAdapterMappingTests {
  @Test(arguments: signInMappingRows)
  func eachAnswerMapsAsTheTableSays(row: SignInMappingRow) {
    let mapped = MegaSDKAdapter.signInError(
      code: row.code,
      message: "MEGA said \(row.code)",
      sentCode: row.sentCode
    )
    #expect(mapped == row.expected, "MEGA \(row.code) mapped to \(mapped)")
  }
}
