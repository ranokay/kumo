#if KUMO_DEBUG
  import Foundation
  import KumoLogic

  extension AppRuntime {
    /// Kumo Dev's GUI check opens the real sign-in window, and for the states a
    /// two-factor Account reaches it puts the form where MEGA's answers put it.
    /// No test Account has two-factor on (`docs/research/mega-two-factor.md`),
    /// so this is how the check reads the code step and its wrong-code error
    /// (ACCOUNT-5). It signs nothing in.
    func previewSignInWindow(step: String) {
      signInForm.reset()
      showSignInWindow()
      switch step {
      case "code":
        signInForm.askForCode()
      case "wrong-code":
        signInForm.askForCode()
        signInForm.fail(Self.message(for: MegaError.twoFactorCodeIncorrect))
      default:
        break
      }
    }
  }
#endif
