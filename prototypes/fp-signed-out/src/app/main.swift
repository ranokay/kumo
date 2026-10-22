// PROTOTYPE, throwaway host app: a command-line switchboard for the test domain's signed-out modes.
import FileProvider
import Foundation

let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier(domainIdentifier), displayName: domainDisplayName)
let args = Array(CommandLine.arguments.dropFirst())

func waitFor(_ body: (@escaping () -> Void) -> Void) {
    let done = DispatchSemaphore(value: 0)
    body { done.signal() }
    done.wait()
}

func describe(_ error: Error?) -> String {
    guard let error = error as NSError? else { return "ok" }
    return "error \(error.domain) \(error.code): \(error.localizedDescription)"
}

func stamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f.string(from: Date())
}

var manager: NSFileProviderManager {
    guard let m = NSFileProviderManager(for: domain) else { print("no manager for domain"); exit(1) }
    return m
}

func signal() {
    waitFor { done in manager.signalEnumerator(for: .workingSet) { print(stamp(), "signalEnumerator(workingSet):", describe($0)); done() } }
}

func node(_ path: String) -> Node {
    guard let n = Disk.read().node(atPath: path) else { print("no item at \(path)"); exit(1) }
    return n
}

switch (args.first, args.count) {
case ("add", 1):
    waitFor { done in NSFileProviderManager.add(domain) { print(stamp(), "add:", describe($0)); done() } }
case ("remove", 2):
    let modes: [String: NSFileProviderManager.DomainRemovalMode] =
        ["preserve-dirty": .preserveDirtyUserData, "preserve-downloaded": .preserveDownloadedUserData, "remove-all": .removeAll]
    guard let mode = modes[args[1]] else { print("mode: preserve-dirty | preserve-downloaded | remove-all"); exit(1) }
    waitFor { done in
        NSFileProviderManager.remove(domain, mode: mode) { url, error in
            print(stamp(), "remove(\(args[1])): preservedLocation \(url?.path ?? "nil"), \(describe(error))")
            done()
        }
    }
case ("auth-fail", 2) where ["on", "off"].contains(args[1]):
    Disk.update { $0.authFail = args[1] == "on" }
    print(stamp(), "authFail", args[1])
case ("signal-resolved", 1):
    waitFor { done in
        manager.signalErrorResolved(NSFileProviderError(.notAuthenticated)) { print(stamp(), "signalErrorResolved(notAuthenticated):", describe($0)); done() }
    }
case ("disconnect", _):
    let temporary = args.contains("--temporary")
    let reason = args.dropFirst().filter { $0 != "--temporary" }.first ?? "Signed out of MEGA. Sign in to Kumo to reconnect."
    waitFor { done in
        manager.disconnect(reason: reason, options: temporary ? [.temporary] : []) {
            print(stamp(), "disconnect(temporary: \(temporary), reason: \"\(reason)\"):", describe($0)); done()
        }
    }
case ("reconnect", 1):
    waitFor { done in manager.reconnect { print(stamp(), "reconnect:", describe($0)); done() } }
case ("domains", 1):
    waitFor { done in
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
            if let error { print("getDomains:", describe(error)) }
            for d in domains {
                print("\(d.identifier.rawValue) \"\(d.displayName)\" userEnabled \(d.userEnabled) isDisconnected \(d.isDisconnected) hidden \(d.isHidden)")
            }
            if domains.isEmpty { print("(no domains)") }
            done()
        }
    }
case ("root", 1):
    waitFor { done in
        manager.getUserVisibleURL(for: .rootContainer) { url, error in print(url?.path ?? describe(error)); done() }
    }
case ("signal", 1):
    signal()
case ("reset", 1):
    Disk.reset()
    signal()
case ("download", 2), ("evict", 2):
    let n = node(args[1])
    waitFor { done in
        let report: (Error?) -> Void = { print(stamp(), "\(args[0]) \(args[1]):", describe($0)); done() }
        if args[0] == "download" { manager.requestDownloadForItem(withIdentifier: .init(n.id), completionHandler: report) }
        else { manager.evictItem(identifier: .init(n.id), completionHandler: report) }
    }
case ("stabilize", 1):
    waitFor { done in manager.waitForStabilization { print(stamp(), "waitForStabilization:", describe($0)); done() } }
case ("show", 1):
    let s = Disk.read()
    print("authFail \(s.authFail), gen \(s.gen)")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            print(String(repeating: "  ", count: depth) + "\(n.name)  [\(n.id)] gen \(n.gen) contentGen \(n.contentGen) size \(n.size)")
            walk(n.id, depth + 1)
        }
    }
    walk(rootID, 0)
case ("cat", 2):
    print(String(decoding: (try? Data(contentsOf: Disk.blob(node(args[1]).id))) ?? Data(), as: UTF8.self), terminator: "")
default:
    print("""
        usage: KumoSignedOutProto add | remove preserve-dirty|preserve-downloaded|remove-all
          auth-fail on|off | signal-resolved | disconnect [--temporary] [reason] | reconnect
          domains | root | signal | reset | download <path> | evict <path> | stabilize | show | cat <path>
        """)
    exit(2)
}
