// PROTOTYPE, throwaway host app: adds and removes domains, watches for the System Settings switch, and
// tries the manager calls Kumo's app makes, so each can be read while the switch is off.
import FileProvider
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func stamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f.string(from: Date())
}

/// Waits for a completion handler, giving up after `seconds` so a call the system never answers shows as such.
func waitFor(_ what: String, seconds: Double = 15, _ body: (@escaping () -> Void) -> Void) {
    let done = DispatchSemaphore(value: 0)
    body { done.signal() }
    if done.wait(timeout: .now() + seconds) == .timedOut { print(stamp(), "\(what): no answer after \(Int(seconds)) s") }
}

func describe(_ error: Error?) -> String {
    guard let error = error as NSError? else { return "ok" }
    return "error \(error.domain) \(error.code): \(error.localizedDescription)"
}

func allDomains() -> [NSFileProviderDomain] {
    var result: [NSFileProviderDomain] = []
    waitFor("getDomains") { done in
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
            if let error { print(stamp(), "getDomains:", describe(error)) }
            result = domains
            done()
        }
    }
    return result
}

func line(_ d: NSFileProviderDomain) -> String {
    "\(d.identifier.rawValue) \"\(d.displayName)\" userEnabled \(d.userEnabled) disconnected \(d.isDisconnected) hidden \(d.isHidden)"
}

/// The registered domain, or one built from the identifier when getDomains doesn't list it.
func domain(_ id: String) -> NSFileProviderDomain {
    if let d = allDomains().first(where: { $0.identifier.rawValue == id }) { return d }
    print(stamp(), "getDomains doesn't list \(id); using a domain built from the identifier")
    return NSFileProviderDomain(identifier: .init(id), displayName: id)
}

func manager(_ id: String) -> NSFileProviderManager {
    guard let m = NSFileProviderManager(for: domain(id)) else { print(stamp(), "no manager for \(id)"); exit(1) }
    return m
}

func printDomains() {
    let domains = allDomains()
    if domains.isEmpty { print("(no domains)") }
    for d in domains { print(line(d)) }
}

func node(_ id: String, _ path: String) -> Node {
    guard let n = Disk(domain: id).read().node(atPath: path) else { print("no item at \(path) in \(id)"); exit(1) }
    return n
}

final class Collect: NSObject, NSFileProviderEnumerationObserver {
    var items: [NSFileProviderItem] = []
    var outcome = ""
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func didEnumerate(_ updatedItems: [NSFileProviderItem]) { items += updatedItems }
    func finishEnumerating(upTo nextPage: NSFileProviderPage?) { outcome = nextPage == nil ? "ok" : "ok, more pages"; done() }
    func finishEnumeratingWithError(_ error: Error) { outcome = describe(error); done() }
}

/// The pending set: what the system still has to send to the extension.
func pending(_ id: String) {
    let enumerator = manager(id).enumeratorForPendingItems()
    var collect: Collect?
    waitFor("pending set") { done in
        collect = Collect(done)
        enumerator.enumerateItems(for: collect!, startingAt: NSFileProviderPage(Data()))
    }
    guard let collect else { return }
    print(stamp(), "pending set of \(id): \(collect.outcome), \(collect.items.count) items")
    for item in collect.items {
        let uploadError = (item.uploadingError ?? nil).map { describe($0) } ?? "none"
        print("    \(item.filename) [\(item.itemIdentifier.rawValue)] uploaded \(String(describing: item.isUploaded)) uploadingError \(uploadError)")
    }
    enumerator.invalidate()
}

func signal(_ id: String) {
    waitFor("signalEnumerator") { done in
        manager(id).signalEnumerator(for: .workingSet) { print(stamp(), "signalEnumerator(workingSet) \(id):", describe($0)); done() }
    }
}

func onOff(_ value: String) -> Bool {
    guard ["on", "off"].contains(value) else { print("on | off"); exit(2) }
    return value == "on"
}

switch (args.first, args.count) {
case ("add", 3):
    let d = NSFileProviderDomain(identifier: .init(args[1]), displayName: args[2])
    waitFor("add") { done in NSFileProviderManager.add(d) { print(stamp(), "add \(args[1]) \"\(args[2])\":", describe($0)); done() } }
    printDomains()
case ("remove", 3):
    let modes: [String: NSFileProviderManager.DomainRemovalMode] =
        ["preserve-dirty": .preserveDirtyUserData, "preserve-downloaded": .preserveDownloadedUserData, "remove-all": .removeAll]
    guard let mode = modes[args[2]] else { print("mode: preserve-dirty | preserve-downloaded | remove-all"); exit(2) }
    waitFor("remove") { done in
        NSFileProviderManager.remove(domain(args[1]), mode: mode) { url, error in
            print(stamp(), "remove \(args[1]) (\(args[2])): preservedLocation \(url?.path ?? "nil"), \(describe(error))")
            done()
        }
    }
    printDomains()
case ("domains", 1):
    printDomains()
case ("watch", _):
    // NSFileProviderDomainDidChange is posted only after getDomains has been called once (NSFileProviderDomain.h).
    let poll = Double(args.dropFirst().first ?? "") ?? 2
    func snapshot() -> String { allDomains().map(line).joined(separator: " | ") }
    var last = snapshot()
    print(stamp(), "watch pid \(getpid()), polling every \(poll) s:", last)
    let center = NotificationCenter.default
    center.addObserver(forName: .fileProviderDomainDidChange, object: nil, queue: .main) { n in
        let now = snapshot()
        print(stamp(), "NSFileProviderDomainDidChange object \(String(describing: n.object)) userInfo \(n.userInfo ?? [:]):", now == last ? "(no change)" : now)
        last = now
    }
    center.addObserver(forName: .fileProviderPendingSetDidChange, object: nil, queue: .main) { n in
        print(stamp(), "NSFileProviderPendingSetDidChange object \(String(describing: n.object))")
    }
    Timer.scheduledTimer(withTimeInterval: poll, repeats: true) { _ in
        let now = snapshot()
        if now != last { print(stamp(), "poll saw a change with no notification:", now); last = now }
    }
    RunLoop.main.run()
case ("url", 2):
    waitFor("getUserVisibleURL") { done in
        manager(args[1]).getUserVisibleURL(for: .rootContainer) { url, error in print(stamp(), "root URL:", url?.path ?? describe(error)); done() }
    }
case ("signal", 2):
    signal(args[1])
case ("signal-resolved", 2):
    waitFor("signalErrorResolved") { done in
        manager(args[1]).signalErrorResolved(NSFileProviderError(.serverUnreachable)) {
            print(stamp(), "signalErrorResolved(serverUnreachable) \(args[1]):", describe($0)); done()
        }
    }
case ("stabilize", 2):
    waitFor("waitForStabilization", seconds: 30) { done in
        manager(args[1]).waitForStabilization { print(stamp(), "waitForStabilization \(args[1]):", describe($0)); done() }
    }
case ("pending", 2):
    pending(args[1])
case ("download", 3), ("evict", 3):
    let n = node(args[1], args[2])
    waitFor(args[0]) { done in
        let report: (Error?) -> Void = { print(stamp(), "\(args[0]) \(args[2]):", describe($0)); done() }
        let m = manager(args[1])
        if args[0] == "download" { m.requestDownloadForItem(withIdentifier: .init(n.id), completionHandler: report) }
        else { m.evictItem(identifier: .init(n.id), completionHandler: report) }
    }
case ("refuse", 3):
    let value = onOff(args[2])
    Disk(domain: args[1]).update { $0.refuse = value }
    print(stamp(), "refuse \(args[1]) \(args[2])")
case ("hold", 3):
    let value = onOff(args[2])
    Disk(domain: args[1]).update { $0.hold = value }
    print(stamp(), "hold \(args[1]) \(args[2])")
case ("cloud-edit", 3):
    // A change made on MEGA by someone else, followed by the signal Kumo's app would send.
    let disk = Disk(domain: args[1])
    let n = node(args[1], args[2])
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try? Data("\(n.name) [\(args[1])/\(n.id)]\nCloud copy, version \(n.contentGen + 1), changed on MEGA at \(stamp()).\n".utf8).write(to: tmp)
    disk.update { disk.write(n.id, from: tmp, in: &$0) }
    print(stamp(), "cloud-edit \(args[2]) → version \(n.contentGen + 1)")
    signal(args[1])
case ("show", 2):
    let s = Disk(domain: args[1]).read()
    print("refuse \(s.refuse), hold \(s.hold), gen \(s.gen)")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            print(String(repeating: "  ", count: depth) + "\(n.name)  [\(n.id)] gen \(n.gen) contentGen \(n.contentGen) size \(n.size)")
            walk(n.id, depth + 1)
        }
    }
    walk(rootID, 0)
case ("cat", 3):
    print(String(decoding: (try? Data(contentsOf: Disk(domain: args[1]).blob(node(args[1], args[2]).id))) ?? Data(), as: UTF8.self), terminator: "")
default:
    print("""
        usage: KumoSwitchProto add <id> <display name> | remove <id> preserve-dirty|preserve-downloaded|remove-all | domains
          watch [poll seconds] | url <id> | signal <id> | signal-resolved <id> | stabilize <id> | pending <id>
          download <id> <path> | evict <id> <path> | refuse <id> on|off | hold <id> on|off
          cloud-edit <id> <path> | show <id> | cat <id> <path>      (paths relative to the Drive root)
        """)
    exit(2)
}
