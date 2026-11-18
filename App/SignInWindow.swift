import AppKit
import SwiftUI

@MainActor
final class SignInWindowController: NSWindowController {
  /// Clears the form when the user closes the window with the red button or
  /// Cmd-W, the paths that never reach `AppRuntime.finishSignIn`.
  private final class CloseWatcher: NSObject, NSWindowDelegate {
    weak var runtime: AppRuntime?

    func windowWillClose(_ notification: Notification) {
      runtime?.signInForm.reset()
    }
  }

  private let closeWatcher = CloseWatcher()

  init(runtime: AppRuntime) {
    let hosting = NSHostingController(rootView: SignInView(runtime: runtime))
    let window = NSWindow(contentViewController: hosting)
    window.title = "Sign In to MEGA"
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.center()
    closeWatcher.runtime = runtime
    window.delegate = closeWatcher
    super.init(window: window)
  }

  func show() {
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  required init?(coder _: NSCoder) {
    nil
  }
}

struct SignInView: View {
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Sign In to MEGA")
        .font(.title2)

      switch runtime.signInForm.step {
      case .credentials:
        Text("Kumo keeps a Session, never your password.")
          .font(.caption)
          .foregroundStyle(.secondary)

        TextField("Email", text: $runtime.signInForm.email)
          .textFieldStyle(.roundedBorder)
          .disabled(runtime.signInForm.isSigningIn)
        SecureField("Password", text: $runtime.signInForm.password)
          .textFieldStyle(.roundedBorder)
          .disabled(runtime.signInForm.isSigningIn)
      case .code:
        Text("MEGA asked for the code from your authenticator app.")
          .font(.callout)
        TextField("Two-factor code", text: $runtime.signInForm.code)
          .textFieldStyle(.roundedBorder)
          .disabled(runtime.signInForm.isSigningIn)
      }

      if let error = runtime.signInForm.error {
        Text(error)
          .font(.callout)
          .foregroundStyle(.red)
      }
      if let progress = runtime.signInForm.progress {
        Text(progress)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      HStack {
        Spacer()
        switch runtime.signInForm.step {
        case .credentials:
          Button("Sign In") {
            runtime.signIn()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(
            runtime.isSignInInFlight || runtime.signInForm.isSigningIn
              || runtime.signInForm.email.isEmpty
          )
        case .code:
          Button("Sign In") {
            runtime.submitSignInCode()
          }
          .keyboardShortcut(.defaultAction)
          .disabled(
            runtime.isSignInInFlight || runtime.signInForm.isSigningIn
              || runtime.signInForm.code.isEmpty
          )
        }
      }
    }
    .padding(20)
    .frame(width: 380, alignment: .leading)
  }
}
