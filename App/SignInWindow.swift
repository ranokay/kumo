import AppKit
import SwiftUI

@MainActor
final class SignInWindowController: NSWindowController {
  init(runtime: AppRuntime) {
    let hosting = NSHostingController(rootView: SignInView(runtime: runtime))
    let window = NSWindow(contentViewController: hosting)
    window.title = "Sign In to MEGA"
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.center()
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
      Text("Kumo keeps a Session, never your password.")
        .font(.caption)
        .foregroundStyle(.secondary)

      TextField("Email", text: $runtime.signInEmail)
        .textFieldStyle(.roundedBorder)
      SecureField("Password", text: $runtime.signInPassword)
        .textFieldStyle(.roundedBorder)

      if let error = runtime.signInError {
        Text(error)
          .font(.callout)
          .foregroundStyle(.red)
      }
      if let progress = runtime.progressText {
        Text(progress)
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      HStack {
        Spacer()
        Button("Sign In") {
          runtime.signIn()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(runtime.isSigningIn || runtime.signInEmail.isEmpty)
      }
    }
    .padding(20)
    .frame(width: 380, alignment: .leading)
  }
}
