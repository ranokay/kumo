// PROTOTYPE, throwaway host app: adds Drives, changes how the extension answers fetchThumbnails, and makes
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
case ("url", 2):
    let m = manager(args[1])
    waitFor("getUserVisibleURL") { done in
        m.getUserVisibleURL(for: .rootContainer) { url, error in print(url?.path ?? describe(error)); done() }
    }
case ("mode", 4):
    // How fetchThumbnails answers for one file: ok, nil, error:<name>, delay:<s>, hang, global:<name>.
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { $0.nodes[n.id]?.mode = args[3] }
    print(stamp(), "mode \(args[2]) → \(args[3]) (no version change)")
case ("policy", 3):
    Disk(domain: args[1]).update { $0.policy = args[2] }
    print(stamp(), "policy → \(args[2])")
case ("pad", 3):
    Disk(domain: args[1]).update { $0.pad = args[2] == "on" }
    print(stamp(), "pad → \(args[2])")
case ("rate", 3):
    Disk(domain: args[1]).update { $0.rate = Double(args[2]) ?? 0 }
    print(stamp(), "download rate → \(args[2]) MB/s")
case ("version", 3), ("version", 4):
    // A new version on MEGA: a new content version, optionally with another asset's content and images.
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { s in
        s.gen += 1
        s.nodes[n.id]?.gen = s.gen
        s.nodes[n.id]?.cver += 1
        if args.count == 4 {
            let (t, p) = images(of: args[3])
            s.nodes[n.id]?.asset = args[3]; s.nodes[n.id]?.size = assetSize(args[3])
            s.nodes[n.id]?.thumb = t; s.nodes[n.id]?.preview = p
        }
    }
    print(stamp(), "version \(args[2]) → v\(n.cver + 1)" + (args.count == 4 ? " with \(args[3])" : ""))
    signal(args[1])
case ("images", 5):
    // What MEGA holds for a file, without a new version: images <id> <path> <thumb|-> <preview|->.
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { s in
        s.nodes[n.id]?.thumb = args[3] == "-" ? nil : args[3]
        s.nodes[n.id]?.preview = args[4] == "-" ? nil : args[4]
    }
    print(stamp(), "images \(args[2]) → thumb \(args[3]) preview \(args[4]) (no version change)")
case ("rename", 4):
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { s in s.gen += 1; s.nodes[n.id]?.gen = s.gen; s.nodes[n.id]?.name = args[3] }
    print(stamp(), "rename \(args[2]) → \(args[3]) (metadata only)")
    signal(args[1])
case ("touch", 3):
    // A metadata-only change with the same name: a new metadata version, the same content version.
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { s in s.gen += 1; s.nodes[n.id]?.gen = s.gen }
    print(stamp(), "touch \(args[2]) (metadata version only)")
    signal(args[1])
case ("download", 3):
    let m = manager(args[1]), n = node(args[1], args[2])
    waitFor("requestDownloadForItem", seconds: 600) { done in m.requestDownloadForItem(withIdentifier: .init(n.id)) { print(stamp(), "download \(args[2]):", describe($0)); done() } }
case ("evict", 3):
    let m = manager(args[1]), n = node(args[1], args[2])
    waitFor("evictItem") { done in m.evictItem(identifier: .init(n.id)) { print(stamp(), "evict \(args[2]):", describe($0)); done() } }
case ("show", 2):
    let s = Disk(domain: args[1]).read()
    print("gen \(s.gen), \(s.nodes.count) items, policy \(s.policy), pad \(s.pad), rate \(s.rate) MB/s")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            let detail = n.folder ? "" : "  v\(n.cver) \(n.asset ?? "") \(n.size) B thumb \(n.thumb ?? "-") preview \(n.preview ?? "-")" + (n.mode == "ok" ? "" : " mode \(n.mode)")
            print(String(repeating: "  ", count: depth) + n.name + detail)
            if n.name != "Many" { walk(n.id, depth + 1) }
        }
    }
    walk(rootID, 0)
default:
    print("""
        usage: KumoThumbProto add <id> <display name> | remove <id> | domains | signal <id> | url <id> | show <id>
          mode <id> <path> <ok|nil|error:<name>|delay:<s>|hang|global:<name>> | policy <id> <thumb|preview|bysize:<px>>
          pad <id> on|off | rate <id> <MB/s> | images <id> <path> <thumb|-> <preview|->
          version <id> <path> [asset] | rename <id> <path> <name> | touch <id> <path> | download <id> <path> | evict <id> <path>
        """)
    exit(2)
}
