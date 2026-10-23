// PROTOTYPE, throwaway host app: adds Drives with or without `supportsStringSearchRequest`, and makes changes
// in their fake clouds followed by the signal Kumo's app would send, so the run can time Spotlight's updates.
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
    for d in domains {
        print("\(d.identifier.rawValue) \"\(d.displayName)\" userEnabled \(d.userEnabled) supportsStringSearchRequest \(d.supportsStringSearchRequest) supportsSyncingTrash \(d.supportsSyncingTrash)")
    }
}

func domain(_ id: String) -> NSFileProviderDomain {
    guard let d = allDomains().first(where: { $0.identifier.rawValue == id }) else { print("no domain \(id)"); exit(1) }
    return d
}

func signal(_ id: String) {
    guard let m = NSFileProviderManager(for: domain(id)) else { print("no manager for \(id)"); exit(1) }
    waitFor("signalEnumerator") { done in
        m.signalEnumerator(for: .workingSet) { print(stamp(), "signalEnumerator(workingSet) \(id):", describe($0)); done() }
    }
}

func node(_ id: String, _ path: String) -> Node {
    guard let n = Disk(domain: id).read().node(atPath: path) else { print("no item at \(path) in \(id)"); exit(1) }
    return n
}

switch (args.first, args.count) {
case ("add", 3), ("add", 4):
    let d = NSFileProviderDomain(identifier: .init(args[1]), displayName: args[2])
    d.supportsSyncingTrash = true
    d.supportsStringSearchRequest = args.count == 4 && args[3] == "search"
    _ = Disk(domain: args[1]).read() // seeds the fake cloud before the extension first enumerates it
    waitFor("add") { done in NSFileProviderManager.add(d) { print(stamp(), "add \(args[1]) \"\(args[2])\" search \(d.supportsStringSearchRequest):", describe($0)); done() } }
    printDomains()
case ("remove", 2):
    waitFor("remove") { done in
        NSFileProviderManager.remove(domain(args[1]), mode: .removeAll) { _, error in print(stamp(), "remove \(args[1]):", describe(error)); done() }
    }
    printDomains()
case ("domains", 1):
    printDomains()
case ("signal", 2):
    signal(args[1])
case ("url", 2):
    guard let m = NSFileProviderManager(for: domain(args[1])) else { exit(1) }
    waitFor("getUserVisibleURL") { done in
        m.getUserVisibleURL(for: .rootContainer) { url, error in print(url?.path ?? describe(error)); done() }
    }
case ("cloud-add", 4):
    // A new file on MEGA: <folder path> <name>.
    let parent = args[2] == "/" ? rootID : node(args[1], args[2]).id
    let disk = Disk(domain: args[1])
    disk.update { s in
        s.gen += 1
        let nid = String(UUID().uuidString.prefix(8)).lowercased()
        // A name ending in "/" adds a folder.
        let folder = args[3].hasSuffix("/")
        s.nodes[nid] = Node(id: nid, parent: parent, name: folder ? String(args[3].dropLast()) : args[3], folder: folder, gen: s.gen, size: folder ? 0 : 5)
        if !folder { try? Data("added".utf8).write(to: disk.blob(nid)) }
    }
    print(stamp(), "cloud-add \(args[2])/\(args[3])")
    signal(args[1])
case ("cloud-rename", 4):
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { s in s.nodes[n.id]?.name = args[3]; s.touch(n.id) }
    print(stamp(), "cloud-rename \(args[2]) → \(args[3])")
    signal(args[1])
case ("cloud-delete", 3):
    let n = node(args[1], args[2])
    Disk(domain: args[1]).update { $0.remove(n.id) }
    print(stamp(), "cloud-delete \(args[2])")
    signal(args[1])
case ("walk", 2):
    // Lists every folder of the Drive from this sandboxed app, as Kumo's app would to put every item on disk.
    guard let m = NSFileProviderManager(for: domain(args[1])) else { exit(1) }
    var root: URL?
    waitFor("getUserVisibleURL") { done in m.getUserVisibleURL(for: .rootContainer) { url, error in root = url; if let error { print(describe(error)) }; done() } }
    guard let root else { exit(1) }
    let start = Date()
    var count = 0, failures = 0
    let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: []) { url, error in
        failures += 1; print("walk error at \(url.path): \(error.localizedDescription)"); return true
    }
    while walker?.nextObject() != nil { count += 1 }
    print(stamp(), "walk \(args[1]): \(count) entries, \(failures) errors, \(String(format: "%.1f", Date().timeIntervalSince(start))) s")
case ("download", 3):
    // requestDownloadForItem on a folder, as an alternative to listing it with FileManager.
    guard let m = NSFileProviderManager(for: domain(args[1])) else { exit(1) }
    let n = node(args[1], args[2])
    waitFor("requestDownloadForItem") { done in m.requestDownloadForItem(withIdentifier: .init(n.id)) { print(stamp(), "download \(args[2]):", describe($0)); done() } }
case ("evict", 3):
    // What Finder's Remove Download calls, here on a folder, to see whether its items leave Spotlight.
    guard let m = NSFileProviderManager(for: domain(args[1])) else { exit(1) }
    let n = node(args[1], args[2])
    waitFor("evictItem") { done in m.evictItem(identifier: .init(n.id)) { print(stamp(), "evict \(args[2]):", describe($0)); done() } }
case ("show", 2):
    let s = Disk(domain: args[1]).read()
    print("gen \(s.gen), \(s.nodes.count) items")
    func walk(_ id: String, _ depth: Int) {
        for n in s.children(of: id) {
            print(String(repeating: "  ", count: depth) + "\(n.name)  [\(n.id)]" + (n.outsideWorkingSet ? "  (outside the working set)" : ""))
            if n.name != "Bulk" { walk(n.id, depth + 1) }
        }
    }
    walk(rootID, 0)
    print("Trash")
    walk(trashID, 1)
default:
    print("""
        usage: KumoSearchProto add <id> <display name> [search] | remove <id> | domains | signal <id> | url <id> | walk <id>
          cloud-add <id> <folder path or /> <name> | cloud-rename <id> <path> <new name> | cloud-delete <id> <path> | show <id>
        """)
    exit(2)
}
