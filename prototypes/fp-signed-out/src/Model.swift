// PROTOTYPE, throwaway. Shared by the app and the extension: a small fake Drive tree and the
// signed-out switch, persisted as JSON in the app-group container.
import Foundation

let appBundleID = "dev.ranokay.kumoproto.signedout"
let extBundleID = appBundleID + ".ext"
let groupID = "2W2K6387KJ.group." + appBundleID
let domainIdentifier = "signedout"
let domainDisplayName = "Kumo Signed-out Prototype"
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
    /// Mode (a): the extension refuses fetchContents, createItem, modifyItem and deleteItem with notAuthenticated.
    var authFail = false
}

enum Disk {
    static let lock = NSLock()
    static var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)!
            .appendingPathComponent("PROTOTYPE-fp-signed-out-wipe-me")
    }
    static var stateURL: URL { dir.appendingPathComponent("state.json") }
    static func blob(_ id: String) -> URL { dir.appendingPathComponent("blobs").appendingPathComponent(id) }

    static func update<T>(_ body: (inout Store) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        var store = load()
        let result = try body(&store)
        try? JSONEncoder().encode(store).write(to: stateURL, options: .atomic)
        return result
    }

    static func read() -> Store {
        lock.lock(); defer { lock.unlock() }
        return load()
    }

    private static func load() -> Store {
        if let data = try? Data(contentsOf: stateURL), let s = try? JSONDecoder().decode(Store.self, from: data) { return s }
        try? FileManager.default.createDirectory(at: dir.appendingPathComponent("blobs"), withIntermediateDirectories: true)
        var seed = Seed()
        let s = seed.run()
        try? JSONEncoder().encode(s).write(to: stateURL, options: .atomic)
        return s
    }

    /// Replaces the tree with a fresh seed; old items become tombstones so the change anchor sees the difference.
    static func reset() {
        let old = read()
        try? FileManager.default.removeItem(at: dir)
        update { s in
            s.gen = max(s.gen, old.gen) + 1
            for id in s.nodes.keys { s.nodes[id]?.gen = s.gen }
            for id in old.nodes.keys { s.tombstones[id] = s.gen }
        }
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

    mutating func remove(_ id: String) {
        for d in descendants(of: id) + [nodes[id]].compactMap({ $0 }) {
            gen += 1
            nodes[d.id] = nil
            tombstones[d.id] = gen
            try? FileManager.default.removeItem(at: Disk.blob(d.id))
        }
    }
}

/// One folder per experiment, so each step starts from items no earlier step touched.
struct Seed {
    private var s = Store()

    mutating func run() -> Store {
        for step in ["Baseline", "Auth", "Disconnect", "Temporary"] {
            let f = folder(step, in: rootID)
            file("open-me.txt", in: f)        // stays a Placeholder until the step opens it
            file("open-me-2.txt", in: f)
            file("edit-me.txt", in: f)        // downloaded before the step, then edited during it
            file("read-me.txt", in: f)        // downloaded before the step, then only read
            let never = folder("Never opened", in: f)
            file("inside.txt", in: never)
            let deep = folder("Deeper", in: never)
            file("deep.txt", in: deep)
        }
        let removal = folder("Removal", in: rootID)
        file("dirty.txt", in: removal)        // downloaded, then edited while uploads are refused
        file("clean.txt", in: removal)        // downloaded, unedited
        file("placeholder.txt", in: removal)  // never downloaded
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
            let data = Data("\(name) [\(id)]\nCloud copy, version 1.\n".utf8)
            try? data.write(to: Disk.blob(id))
            n.size = data.count
        }
        s.nodes[id] = n
        return id
    }
}
