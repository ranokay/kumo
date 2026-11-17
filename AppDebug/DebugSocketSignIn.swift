#if KUMO_DEBUG
  import Foundation
  import KumoLogic

  /// The sign-in window states Kumo Dev's GUI checks read. The debug socket's
  /// `showSignInWindow` names one; an unknown name is answered with a failure.
  enum DebugSignInStep: String {
    case credentials
    case code
    case wrongCode = "wrong-code"
  }

  extension AppRuntime {
    /// Kumo Dev's GUI check opens the real sign-in window, and for the states a
    /// two-factor Account reaches it puts the form where MEGA's answers put it.
    /// No test Account has two-factor on (`docs/research/mega-two-factor.md`),
    /// so this is how the check reads the code step and its wrong-code error
    /// (ACCOUNT-5). It signs nothing in.
    func previewSignInWindow(step: DebugSignInStep) {
      signInForm.reset()
      showSignInWindow()
      switch step {
      case .credentials:
        break
      case .code:
        signInForm.askForCode(attemptNumber: signInForm.attemptNumber)
      case .wrongCode:
        signInForm.askForCode(attemptNumber: signInForm.attemptNumber)
        signInForm.fail(
          Self.message(for: MegaError.twoFactorCodeIncorrect),
          attemptNumber: signInForm.attemptNumber
        )
      }
    }
  }
#endif
