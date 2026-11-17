import Testing

@testable import KumoLogic

/// The sign-in window's two-factor step: it asks for the code after the
/// password without the credentials again, shows a refused code, and leaves no
/// password behind when the attempt ends (ACCOUNT-5 to ACCOUNT-7).
@Suite("ACCOUNT-5 to ACCOUNT-7: the sign-in window's two-factor step")
struct SignInFormTests {
  /// ACCOUNT-5: MEGA asked for a code, so the form keeps the credentials the
  /// call needs and asks for the code alone.
  @Test func theCodeStepKeepsTheCredentialsWithoutAskingAgain() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"

    let first = form.beginSignIn()
    #expect(first?.code == nil)
    #expect(form.isSigningIn)
    #expect(form.progress == "Signing in…")

    form.askForCode(attemptNumber: form.attemptNumber)

    #expect(form.step == .code)
    #expect(form.email == "ada@example.com")
    #expect(form.password == "hunter2-trombone", "the code retry lost the password")
    #expect(form.code.isEmpty)
    #expect(form.error == nil)
    #expect(form.progress == nil)
    #expect(!form.isSigningIn)
  }

  /// ACCOUNT-6: a wrong code shows MEGA's refusal and keeps the attempt, so the
  /// user corrects the code instead of retyping the email and password.
  @Test func aWrongCodeShowsItsErrorAndKeepsTheAttempt() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    form.askForCode(attemptNumber: form.attemptNumber)
    form.code = "000000"

    let attempt = form.beginCodeSignIn()
    #expect(
      attempt
        == .init(email: "ada@example.com", password: "hunter2-trombone", code: "000000"))

    form.fail("MEGA didn't accept that code.", attemptNumber: form.attemptNumber)

    #expect(form.error == "MEGA didn't accept that code.")
    #expect(form.step == .code)
    #expect(form.password == "hunter2-trombone", "the retry needs the password again")
    #expect(form.code == "000000")
    #expect(form.progress == nil)
    #expect(!form.isSigningIn)
  }

  /// ACCOUNT-6: nothing is sent for an empty code.
  @Test func anEmptyCodeStartsNothing() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    form.askForCode(attemptNumber: form.attemptNumber)

    #expect(form.beginCodeSignIn() == nil)
    #expect(form.error == "Enter the code from your authenticator app.")
    #expect(!form.isSigningIn)
  }

  /// ACCOUNT-3: credentials MEGA refuses while the code step waits send the
  /// window back to its email and password fields, with the password dropped.
  @Test func refusedCredentialsReturnToTheCredentialsStep() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    form.askForCode(attemptNumber: form.attemptNumber)
    form.code = "481516"

    form.askForCredentials(
      "MEGA didn't accept that email and password.", attemptNumber: form.attemptNumber)

    #expect(form.step == .credentials)
    #expect(form.password.isEmpty)
    #expect(form.code.isEmpty)
    #expect(form.error == "MEGA didn't accept that email and password.")
    #expect(!form.isSigningIn)
    #expect(form.progress == nil)
  }

  /// ACCOUNT-7: a successful sign-in clears the password and the code.
  @Test func aSuccessfulSignInLeavesNoPasswordOrCode() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    form.askForCode(attemptNumber: form.attemptNumber)
    form.code = "481516"
    _ = form.beginCodeSignIn()
    form.applyProgress("Loading 3 of 10…", attemptNumber: form.attemptNumber)
    #expect(form.progress == "Loading 3 of 10…")

    form.reset()

    #expect(form.password.isEmpty)
    #expect(form.code.isEmpty)
    #expect(form.email.isEmpty)
    #expect(form.step == .credentials)
    #expect(form.error == nil)
    #expect(form.progress == nil)
    #expect(!form.isSigningIn)
  }

  /// ACCOUNT-5: closing the window in the code step clears the password too.
  @Test func closingTheWindowLeavesNoPasswordOrCode() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    form.askForCode(attemptNumber: form.attemptNumber)
    form.code = "48"

    form.reset()

    #expect(form.password.isEmpty)
    #expect(form.code.isEmpty)
    #expect(form.error == nil)
    #expect(form.step == .credentials)
  }

  /// A result that comes back after the window closed changes nothing, even
  /// while a new attempt runs.
  @Test func aResultForAClosedAttemptChangesNothing() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    let closed = form.attemptNumber
    form.reset()

    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    let current = form.attemptNumber

    form.applyProgress("Loading 3 of 10…", attemptNumber: closed)
    form.fail("MEGA didn't accept that email and password.", attemptNumber: closed)
    form.askForCode(attemptNumber: closed)
    form.askForCredentials("MEGA didn't accept that email and password.", attemptNumber: closed)

    #expect(form.step == .credentials)
    #expect(form.error == nil)
    #expect(form.progress == "Signing in…", "the closed attempt's progress overwrote this one")
    #expect(form.password == "hunter2-trombone")
    #expect(form.isSigningIn)

    form.applyProgress("Loading 4 of 10…", attemptNumber: current)
    #expect(form.progress == "Loading 4 of 10…")
  }

  /// ACCOUNT-5: the window shows progress while Kumo loads the Account.
  @Test func theWindowShowsProgressWhileTheAccountLoads() {
    var form = SignInForm()
    form.email = "ada@example.com"
    form.password = "hunter2-trombone"
    _ = form.beginSignIn()
    #expect(form.progress == "Signing in…")

    form.applyProgress("Loading 4 of 10…", attemptNumber: form.attemptNumber)
    #expect(form.progress == "Loading 4 of 10…")

    form.fail("MEGA didn't accept that email and password.", attemptNumber: form.attemptNumber)
    #expect(form.progress == nil)
    #expect(form.password.isEmpty, "a wrong password stays no longer than the attempt")
  }
}
