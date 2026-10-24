// PROTOTYPE, throwaway host app: adds Drives, sets how the extension answers partial fetches, and makes
// changes on the fake MEGA followed by the signal Kumo's app would send.
import FileProvider
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let args = Array(CommandLine.arguments.dropFirst())

func stamp() -> String {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f.string(from: Date())
}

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

func printDomains() {
    let domains = allDomains()
    if domains.isEmpty { print("(no domains)") }
    for d in domains { print("\(d.identifier.rawValue) \"\(d.displayName)\" userEnabled \(d.userEnabled)") }
}

func domain(_ id: String) -> NSFileProviderDomain {
    guard let d = allDomains().first(where: { $0.identifier.rawValue == id }) else { print("no domain \(id)"); exit(1) }
    return d
}

func manager(_ id: String) -> NSFileProviderManager {
    guard let m = NSFileProviderManager(for: domain(id)) else { print("no manager for \(id)"); exit(1) }
    return m
}

func signal(_ id: String) {
    let m = manager(id)
    waitFor("signalEnumerator") { done in
        m.signalEnumerator(for: .workingSet) { print(stamp(), "signalEnumerator(workingSet) \(id):", describe($0)); done() }
    }
}

func node(_ id: String, _ path: String) -> Node {
    guard let n = Disk(domain: id).read().node(atPath: path) else { print("no item at \(path) in \(id)"); exit(1) }
    return n
}

/// A change on the fake MEGA: bumps the item's metadata version and signals the working set.
func change(_ id: String, _ path: String, _ what: String, _ body: (inout Node) -> Void) {
    let n = node(id, path)
    Disk(domain: id).update { s in
        s.gen += 1
        s.nodes[n.id]?.gen = s.gen
        body(&s.nodes[n.id]!)
    }
    print(stamp(), what)
    signal(id)
}

final class Collect: NSObject, NSFileProviderEnumerationObserver {
    var items: [NSFileProviderItemProtocol] = []
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) { items += updatedItems }
    func finishEnumerating(upTo nextPage: NSFileProviderPage?) { done() }
    func finishEnumeratingWithError(_ error: Error) { print("error", describe(error)); done() }
}

switch (args.first, args.count) {
case ("add", 3):
    let d = NSFileProviderDomain(identifier: .init(args[1]), displayName: args[2])
    _ = Disk(domain: args[1]).read() // seeds the fake cloud before the extension first enumerates it
    waitFor("add") { done in NSFileProviderManager.add(d) { print(stamp(), "add \(args[1]) \"\(args[2])\":", describe($0)); done() } }
    printDomains()
case ("remove", 2):
    waitFor("remove") { done in
        NSFileProviderManager.remove(domain(args[1]), mode: .removeAll) { _, error in print(stamp(), "remove \(args[1]):", describe(error)); done() }
    }
    try? FileManager.default.removeItem(at: Disk(domain: args[1]).dir)
    printDomains()
case ("domains", 1):
    printDomains()
case ("signal", 2):
    signal(args[1])
case ("url", 2), ("url", 3):
    let m = manager(args[1])
    let item: NSFileProviderItemIdentifier = args.count == 3 ? .init(node(args[1], args[2]).id) : .rootContainer
    waitFor("getUserVisibleURL") { done in
        m.getUserVisibleURL(for: item) { url, error in print(url?.path ?? describe(error)); done() }
    }
case ("policy", 3):
    Disk(domain: args[1]).update { $0.policy = args[2] }
    print(stamp(), "policy → \(args[2])")
case ("latency", 3):
    Disk(domain: args[1]).update { $0.latency = Int(args[2]) ?? 0 }
    print(stamp(), "latency → \(args[2]) ms")
case ("rate", 3):
    Disk(domain: args[1]).update { $0.rate = Double(args[2]) ?? 0 }
    print(stamp(), "rate → \(args[2]) MB/s")
case ("mode", 4):
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { $0.nodes[n.id]?.mode = args[3] }
    print(stamp(), "mode \(args[2]) → \(args[3]) (no version change)")
case ("version", 3):
    // A new version on MEGA: a new content version with the same bytes.
    change(args[1], args[2], "version \(args[2]) → v\(node(args[1], args[2]).cver + 1)") { $0.cver += 1 }
case ("keep", 4):
    let on = args[3] == "on"
    change(args[1], args[2], "keep \(args[2]) → \(on ? "downloadEagerlyAndKeepDownloaded" : "inherited")") { $0.keep = on }
case ("download", 3), ("download", 5):
    let m = manager(args[1]), n = node(args[1], args[2])
    let range = args.count == 5 ? NSRange(location: Int(args[3]) ?? 0, length: Int(args[4]) ?? 0) : nil
    let what = range.map { "\($0.location)+\($0.length)" } ?? "whole"
    let start = Date()
    waitFor("requestDownloadForItem", seconds: 900) { done in
        m.requestDownloadForItem(withIdentifier: .init(n.id), requestedRange: range) {
            print(stamp(), "download \(args[2]) \(what):", describe($0), "after \(Int(Date().timeIntervalSince(start) * 1000)) ms"); done()
        }
    }
case ("evict", 3):
    let m = manager(args[1]), n = node(args[1], args[2])
    waitFor("evictItem") { done in m.evictItem(identifier: .init(n.id)) { print(stamp(), "evict \(args[2]):", describe($0)); done() } }
case ("materialized", 2):
    // The materialized set as the system reports it to the app.
    let m = manager(args[1])
    let enumerator = m.enumeratorForMaterializedItems()
    var collect: Collect?
    waitFor("materialized") { done in
        collect = Collect(done)
        enumerator.enumerateItems(for: collect!, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
    }
    let items = collect?.items ?? []
    print("\(items.count) materialized:", items.map { "\($0.filename) (\($0.itemIdentifier.rawValue))" }.joined(separator: ", "))
case ("show", 2):
    let s = Disk(domain: args[1]).read()
    print("gen \(s.gen), \(s.nodes.count) items, policy \(s.policy), latency \(s.latency) ms, rate \(s.rate) MB/s")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            let detail = n.folder ? "" : "  \(n.id) v\(n.cver) \(n.asset ?? "") \(n.size) B" + (n.mode == "ok" ? "" : " mode \(n.mode)") + (n.keep ? " keep" : "")
            print(String(repeating: "  ", count: depth) + n.name + detail)
            walk(n.id, depth + 1)
        }
    }
    walk(rootID, 0)
default:
    print("""
        usage: KumoPartialProto add <id> <display name> | remove <id> | domains | signal <id> | url <id> [path] | show <id>
          policy <id> exact|ahead:<MiB>|chunk:<MiB>|whole | latency <id> <ms> | rate <id> <MB/s>
          mode <id> <path> ok|fail:<error>|failonce:<error>|failafter:<MiB>:<error>|hang|stale
          version <id> <path> | keep <id> <path> on|off | download <id> <path> [offset length] | evict <id> <path>
          materialized <id>
        """)
    exit(2)
}
