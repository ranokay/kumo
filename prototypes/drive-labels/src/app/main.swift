// PROTOTYPE, throwaway host app: adds, renames and removes domains so Finder's labels can be compared.
import FileProvider
import Foundation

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

func allDomains() -> [NSFileProviderDomain] {
    var result: [NSFileProviderDomain] = []
    waitFor { done in
        NSFileProviderManager.getDomainsWithCompletionHandler { domains, error in
            if let error { print("getDomains:", describe(error)) }
            result = domains
            done()
        }
    }
    return result
}

func rootURL(_ domain: NSFileProviderDomain) -> String {
    guard let manager = NSFileProviderManager(for: domain) else { return "no manager" }
    var text = ""
    waitFor { done in
        manager.getUserVisibleURL(for: .rootContainer) { url, error in text = url?.path ?? describe(error); done() }
    }
    return text
}

func printDomains() {
    let domains = allDomains()
    if domains.isEmpty { print("(no domains)") }
    for d in domains {
        print("\(d.identifier.rawValue) \"\(d.displayName)\" userEnabled \(d.userEnabled) disconnected \(d.isDisconnected) hidden \(d.isHidden)")
        print("    \(rootURL(d))")
    }
}

func remove(_ domain: NSFileProviderDomain) {
    waitFor { done in
        NSFileProviderManager.remove(domain, mode: .removeAll) { _, error in
            print("remove \(domain.identifier.rawValue):", describe(error)); done()
        }
    }
}

switch (args.first, args.count) {
case ("add", 3), ("add-hidden", 3):
    // Adding an existing identifier again updates its display name.
    let domain = NSFileProviderDomain(identifier: .init(args[1]), displayName: args[2])
    domain.isHidden = args[0] == "add-hidden"
    waitFor { done in NSFileProviderManager.add(domain) { print("\(args[0]) \(args[1]) \"\(args[2])\":", describe($0)); done() } }
    printDomains()
case ("remove", 2):
    guard let domain = allDomains().first(where: { $0.identifier.rawValue == args[1] }) else { print("no domain \(args[1])"); exit(1) }
    remove(domain)
    printDomains()
case ("remove-all", 1):
    allDomains().forEach(remove)
    printDomains()
case ("domains", 1):
    printDomains()
default:
    print("usage: add | add-hidden <identifier> <display name> | remove <identifier> | remove-all | domains")
    exit(2)
}
