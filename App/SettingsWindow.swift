import AppKit
import KumoLogic
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController {
  init(runtime: AppRuntime) {
    let hosting = NSHostingController(rootView: SettingsView(runtime: runtime))
    let window = NSWindow(contentViewController: hosting)
    window.title = "Settings"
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

struct SettingsView: View {
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    TabView {
      GeneralSettingsView(runtime: runtime)
        .tabItem {
          Label("General", systemImage: "gearshape")
        }
    }
    .frame(width: 480, height: 380)
  }
}

private struct GeneralSettingsView: View {
  @ObservedObject var runtime: AppRuntime

  var body: some View {
    Form {
      Section {
        Toggle("Open at login", isOn: .constant(LoginItem.isEnabled))
          .disabled(true)
        Text(
          LoginItem.isEnabled
            ? "Always on. While Kumo isn't running, changes made on MEGA don't reach Finder."
            : "While Kumo isn't running, changes made on MEGA don't reach Finder."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
      Section {
        Toggle("Conflicts and errors", isOn: $runtime.notifyConflictsAndErrors)
        Text(
          "A notification when an error starts, a Conflicted copy appears or an edit goes to the Recovered folder."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        Toggle("Finished uploads", isOn: $runtime.notifyFinishedUploads)
        Text("A notification each time a file finishes uploading.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Section {
        Picker("Appearance:", selection: $runtime.appearance) {
          ForEach(KumoAppearance.allCases) { appearance in
            Text(appearance.title).tag(appearance)
          }
        }
        .pickerStyle(.radioGroup)
        Text("System follows the macOS appearance.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .padding()
  }
}
