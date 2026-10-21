// PROTOTYPE, throwaway host app. Manages the test domain, and does the UI work the
// extension hands it: copying a link with a notification, opening mega.nz.
import AppKit
import FileProvider
import UserNotifications

let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("badges"), displayName: "Badges prototype")
let args = Array(CommandLine.arguments.dropFirst())

func waitFor(_ body: (@escaping () -> Void) -> Void) {
    let done = DispatchSemaphore(value: 0)
    body { done.signal() }
    done.wait()
}

func signal() {
    waitFor { done in
        NSFileProviderManager(for: domain)?.signalEnumerator(for: .workingSet) { print("signal:", $0.map { "\($0)" } ?? "ok"); done() }
    }
}

switch args.first {
case "add":
    waitFor { done in NSFileProviderManager.add(domain) { print("add:", $0.map { "\($0)" } ?? "ok"); done() } }
case "remove":
    waitFor { done in NSFileProviderManager.remove(domain) { print("remove:", $0.map { "\($0)" } ?? "ok"); done() } }
case "reset":
    Disk.reset()
    signal()
case "republish":
    Disk.republish()
    signal()
case "signal":
    signal()
case "download-kept":
    // Kumo's app downloads everything under a mark itself (Keep Downloaded ticket); the seed's marks need this once.
    let s = Disk.read()
    let files = s.nodes.values.filter { !$0.folder && ($0.marked || s.context(of: $0.id).underMark) && !s.context(of: $0.id).inTrash }
    let manager = NSFileProviderManager(for: domain)!
    for f in files {
        waitFor { done in
            manager.requestDownloadForItem(withIdentifier: .init(f.id)) {
                print("download \(f.name):", $0.map { "\($0)" } ?? "requested"); done()
            }
        }
    }
case "link" where args.count == 4:
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(args[1], forType: .string)
    let center = UNUserNotificationCenter.current()
    waitFor { done in center.requestAuthorization(options: [.alert]) { granted, _ in print("notifications allowed:", granted); done() } }
    let content = UNMutableNotificationContent()
    content.title = args[2]
    content.body = args[3]
    waitFor { done in center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { _ in done() } }
case "open" where args.count == 2:
    NSWorkspace.shared.open(URL(string: args[1])!)
default:
    print("usage: KumoBadgesProto add | remove | reset | republish | signal | download-kept")
}
