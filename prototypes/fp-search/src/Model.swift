// PROTOTYPE, throwaway. Shared by the app and the extension: one fake cloud per domain, persisted as JSON in
// the app-group container. Each file name carries a "needle" and the domain's identifier, so a search for
// one name finds exactly one item and shows which Drive it came from.
import Foundation

// The bundle ID of the switched-off prototype, which the user already turned on once, so new Drives arrive on.
let appBundleID = "dev.ranokay.kumoproto.switchoff"
let groupID = "2W2K6387KJ.group." + appBundleID
let rootID = "NSFileProviderRootContainerItemIdentifier"
let trashID = "NSFileProviderTrashContainerItemIdentifier"
let bulkFolders = 50, bulkPerFolder = 100

struct Node: Codable {
    var id: String
    var parent: String
    var name: String
    var folder: Bool
    var gen: Int
    var size = 0
    /// Left out of the working set, as an Ignored item or one the headers' default model never reports.
    var outsideWorkingSet = false
}

struct Store: Codable {
    var gen = 1
    var nodes: [String: Node] = [:]
    var tombstones: [String: Int] = [:]
}

struct Disk {
    static let lock = NSLock()
    let domain: String

    var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)!
            .appendingPathComponent("PROTOTYPE-fp-search-wipe-me").appendingPathComponent(domain)
    }
    var stateURL: URL { dir.appendingPathComponent("state.json") }
    func blob(_ id: String) -> URL { dir.appendingPathComponent("blobs").appendingPathComponent(id) }

    func update<T>(_ body: (inout Store) throws -> T) rethrows -> T {
        Disk.lock.lock(); defer { Disk.lock.unlock() }
        var store = load()
        let result = try body(&store)
        try? JSONEncoder().encode(store).write(to: stateURL, options: .atomic)
        return result
    }

    func read() -> Store {
        Disk.lock.lock(); defer { Disk.lock.unlock() }
        return load()
    }

    private func load() -> Store {
        if let data = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(Store.self, from: data) { return s }
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("blobs"), withIntermediateDirectories: true)
        var seed = Seed(disk: self)
        let s = seed.run()
        try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
        return s
    }
}

extension Store {
    func children(of id: String) -> [Node] {
        nodes.values.filter { $0.parent == id }.sorted { $0.name < $1.name }
    }

    func node(atPath path: String) -> Node? {
        var cur = rootID
        for part in path.split(separator: "/").map(String.init) {
            if cur == rootID, part == "Trash" { cur = trashID; continue }
            guard let next = children(of: cur).first(where: { $0.name == part }) else { return nil }
            cur = next.id
        }
        return nodes[cur]
    }

    func path(of id: String) -> String {
        var parts: [String] = []
        var cur = nodes[id]
        while let n = cur { parts.insert(n.name, at: 0); cur = nodes[n.parent] }
        if let first = nodes[id], topParent(of: first) == trashID { parts.insert("Trash", at: 0) }
        return parts.joined(separator: "/")
    }

    private func topParent(of n: Node) -> String {
        var cur = n
        while let p = nodes[cur.parent] { cur = p }
        return cur.parent
    }

    /// Whether the working set reports this item: no node on its path is marked outside it.
    func inWorkingSet(_ n: Node) -> Bool {
        var cur: Node? = n
        while let c = cur { if c.outsideWorkingSet { return false }; cur = nodes[c.parent] }
        return true
    }

    mutating func touch(_ id: String) {
        gen += 1
        nodes[id]?.gen = gen
    }

    mutating func remove(_ id: String) {
        let doomed = nodes.values.filter { n in
            var cur: Node? = n
            while let c = cur { if c.id == id { return true }; cur = nodes[c.parent] }
            return false
        }
        for d in doomed { gen += 1; nodes[d.id] = nil; tombstones[d.id] = gen }
    }
}

/// `Opened/` is listed before the searches, `Never opened/` never is. `Shared with me/` stands in for MEGA's,
/// the Trash holds one item, `Beyond/` sits outside the working set, and `Bulk/` holds 5,000 files to time
/// indexing.
struct Seed {
    let disk: Disk
    private var s = Store()
    init(disk: Disk) { self.disk = disk }

    mutating func run() -> Store {
        let d = disk.domain
        let opened = folder("Opened", in: rootID)
        file("opened-needle-\(d).txt", in: opened)
        file("content-\(d).txt", in: opened, text: "The word zuluword\(d) appears only inside this file.\n")
        let deepest = folder("Deepest", in: folder("Deeper", in: folder("Never opened", in: rootID)))
        file("deep-needle-\(d).txt", in: deepest)
        let shared = folder("From Bob", in: folder("Shared with me", in: rootID))
        file("shared-needle-\(d).txt", in: shared)
        file("trashed-needle-\(d).txt", in: trashID)
        let beyond = folder("Beyond", in: rootID)
        let outside = file("beyond-needle-\(d).txt", in: beyond)
        s.nodes[outside]?.outsideWorkingSet = true
        let bulk = folder("Bulk", in: rootID)
        for f in 0..<bulkFolders {
            let sub = folder(String(format: "bulk-%02d", f), in: bulk)
            for i in 0..<bulkPerFolder { file(String(format: "bulk-\(d)-%04d.dat", f * bulkPerFolder + i), in: sub) }
        }
        return s
    }

    @discardableResult
    private mutating func folder(_ name: String, in parent: String) -> String { add(name, in: parent, folder: true, text: nil) }

    @discardableResult
    private mutating func file(_ name: String, in parent: String, text: String? = nil) -> String {
        add(name, in: parent, folder: false, text: text)
    }

    private mutating func add(_ name: String, in parent: String, folder: Bool, text: String?) -> String {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        var n = Node(id: id, parent: parent, name: name, folder: folder, gen: s.gen)
        if !folder {
            let data = Data((text ?? "\(name) [\(disk.domain)/\(id)]\n").utf8)
            try? data.write(to: disk.blob(id))
            n.size = data.count
        }
        s.nodes[id] = n
        return id
    }
}
