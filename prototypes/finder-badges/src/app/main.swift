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

// Exclusion experiments (EXCLUDED.md). Paths are relative to the Drive's root, e.g. "X/late-folder".
case "show":
    let s = Disk.read()
    print("rulesOn \(s.rulesOn), gen \(s.gen)")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            let flags = [n.hidden ? "hidden" : "", n.excludeLate ? "excludeLate" : "", n.blockUpload ? "blockUpload" : ""].filter { !$0.isEmpty }
            print(String(repeating: "  ", count: depth) + "\(n.name)  [\(n.id)] gen \(n.gen) \(flags.joined(separator: " "))")
            walk(n.id, depth + 1)
        }
    }
    let x = s.node(atPath: args.count > 1 ? args[1] : "X")
    if let x { print("\(x.name) [\(x.id)]"); walk(x.id, 1) }
case "exclude-late" where args.count == 2:
    // Kumo's flow for a synced item a new rule matches: ask for a modifyItem and refuse it.
    guard let n = Disk.read().node(atPath: args[1]) else { print("no item at \(args[1])"); exit(1) }
    Disk.update { $0.nodes[n.id]?.excludeLate = true }
    waitFor { done in
        NSFileProviderManager(for: domain)!.requestModification(of: [.contentModificationDate], forItemWithIdentifier: .init(n.id), options: []) {
            print("requestModification \(n.name) [\(n.id)]:", $0.map { "\($0)" } ?? "ok"); done()
        }
    }
case "hide" where args.count == 2, "unhide" where args.count == 2:
    // Hide: report the item deleted on the working set while keeping it in the fake cloud.
    let hide = args[0] == "hide"
    let found = Disk.update { s -> Node? in
        guard let n = s.node(atPath: args[1]) else { return nil }
        s.nodes[n.id]?.hidden = hide
        s.gen += 1
        if hide { s.tombstones[n.id] = s.gen } else {
            s.tombstones[n.id] = nil
            for d in [n] + s.descendants(of: n.id) { s.touch(d.id) }
        }
        return n
    }
    print(found.map { "\(args[0]) \($0.name) [\($0.id)]" } ?? "no item at \(args[1])")
    signal()
case "block-upload" where args.count == 2, "unblock-upload" where args.count == 2:
    let block = args[0] == "block-upload"
    guard let n = Disk.read().node(atPath: args[1]) else { print("no item at \(args[1])"); exit(1) }
    Disk.update { $0.nodes[n.id]?.blockUpload = block }
    print("\(args[0]) \(n.name) [\(n.id)]")
    if !block {
        waitFor { done in
            NSFileProviderManager(for: domain)!.signalErrorResolved(NSFileProviderError(.cannotSynchronize)) { print("signalErrorResolved(cannotSynchronize):", $0.map { "\($0)" } ?? "ok"); done() }
        }
    }
case "rules" where args.count == 2:
    Disk.update { $0.rulesOn = args[1] == "on" }
    print("rulesOn \(args[1] == "on")")
case "resolve-excluded":
    waitFor { done in
        NSFileProviderManager(for: domain)!.signalErrorResolved(NSFileProviderError(.excludedFromSync)) { print("signalErrorResolved(excludedFromSync):", $0.map { "\($0)" } ?? "ok"); done() }
    }
case "download" where args.count == 2, "evict" where args.count == 2:
    guard let n = Disk.read().node(atPath: args[1]) else { print("no item at \(args[1])"); exit(1) }
    let manager = NSFileProviderManager(for: domain)!
    waitFor { done in
        let report: (Error?) -> Void = { print("\(args[0]) \(n.name):", $0.map { "\($0)" } ?? "ok"); done() }
        if args[0] == "download" { manager.requestDownloadForItem(withIdentifier: .init(n.id), completionHandler: report) }
        else { manager.evictItem(identifier: .init(n.id), completionHandler: report) }
    }
default:
    print("""
        usage: KumoBadgesProto add | remove | reset | republish | signal | download-kept
          show [path] | exclude-late <path> | hide <path> | unhide <path> | block-upload <path> | unblock-upload <path>
          rules on|off | resolve-excluded | download <path> | evict <path>
        """)
}
