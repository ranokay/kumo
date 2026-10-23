// PROTOTYPE, throwaway. Shared by the app and the extension: one small fake cloud per domain and the
// switches that hold uploads, persisted as JSON in the app-group container.
import Foundation

let appBundleID = "dev.ranokay.kumoproto.switchoff"
let groupID = "2W2K6387KJ.group." + appBundleID
let rootID = "NSFileProviderRootContainerItemIdentifier"
let trashID = "NSFileProviderTrashContainerItemIdentifier"

struct Node: Codable {
    var id: String
    var parent: String
    var name: String
    var folder: Bool
    var gen: Int
    var contentGen = 1
    var size = 0
}

struct Store: Codable {
    var gen = 1
    var nodes: [String: Node] = [:]
    var tombstones: [String: Int] = [:]
    /// The extension refuses createItem, modifyItem and deleteItem with serverUnreachable, so changes wait.
    var refuse = false
    /// The extension keeps createItem and modifyItem with contents open until this is off, like an upload in flight.
    var hold = false
}

/// One domain's fake cloud. Each domain gets its own folder, so Drives never see each other's changes.
struct Disk {
    static let lock = NSLock()
    let domain: String

    var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)!
            .appendingPathComponent("PROTOTYPE-fp-switched-off-wipe-me").appendingPathComponent(domain)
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

    /// Stores new contents for an item and bumps its versions, as an upload or a change on MEGA would.
    func write(_ id: String, from url: URL, in s: inout Store) {
        try? FileManager.default.removeItem(at: blob(id))
        try? FileManager.default.copyItem(at: url, to: blob(id))
        s.nodes[id]?.size = (try? FileManager.default.attributesOfItem(atPath: blob(id).path)[.size] as? Int) ?? 0
        s.nodes[id]?.contentGen += 1
        s.touch(id)
    }
}

extension Store {
    func children(of id: String) -> [Node] {
        nodes.values.filter { $0.parent == id }.sorted { $0.name < $1.name }
    }

    func descendants(of id: String) -> [Node] {
        children(of: id).flatMap { [$0] + descendants(of: $0.id) }
    }

    func node(atPath path: String) -> Node? {
        var cur = rootID
        for part in path.split(separator: "/").map(String.init) {
            guard let next = children(of: cur).first(where: { $0.name == part }) else { return nil }
            cur = next.id
        }
        return nodes[cur]
    }

    func path(of id: String) -> String {
        var parts: [String] = []
        var cur = nodes[id]
        while let n = cur { parts.insert(n.name, at: 0); cur = nodes[n.parent] }
        return parts.joined(separator: "/")
    }

    mutating func touch(_ id: String) {
        gen += 1
        nodes[id]?.gen = gen
    }

    mutating func remove(_ id: String, disk: Disk) {
        for d in descendants(of: id) + [nodes[id]].compactMap({ $0 }) {
            gen += 1
            nodes[d.id] = nil
            tombstones[d.id] = gen
            try? FileManager.default.removeItem(at: disk.blob(d.id))
        }
    }
}

/// `Kept/` is downloaded before the switch goes off, except `open-me.txt`. `Never opened/` is never browsed
/// before it. `Waiting/` holds the changes left unsynced, and `Offline/` takes files created while it is off.
struct Seed {
    let disk: Disk
    private var s = Store()
    init(disk: Disk) { self.disk = disk }

    mutating func run() -> Store {
        let kept = folder("Kept", in: rootID)
        file("read-me.txt", in: kept)
        file("edit-me.txt", in: kept)
        file("open-me.txt", in: kept)
        let never = folder("Never opened", in: rootID)
        file("inside.txt", in: never)
        file("deep.txt", in: folder("Deeper", in: never))
        let waiting = folder("Waiting", in: rootID)
        file("refused.txt", in: waiting)
        file("held.txt", in: waiting)
        folder("Offline", in: rootID)
        return s
    }

    @discardableResult
    private mutating func folder(_ name: String, in parent: String) -> String { add(name, in: parent, folder: true) }

    @discardableResult
    private mutating func file(_ name: String, in parent: String) -> String { add(name, in: parent, folder: false) }

    private mutating func add(_ name: String, in parent: String, folder: Bool) -> String {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        var n = Node(id: id, parent: parent, name: name, folder: folder, gen: s.gen)
        if !folder {
            let data = Data("\(name) [\(disk.domain)/\(id)]\nCloud copy, version 1.\n".utf8)
            try? data.write(to: disk.blob(id))
            n.size = data.count
        }
        s.nodes[id] = n
        return id
    }
}
