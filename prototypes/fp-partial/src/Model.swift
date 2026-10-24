// PROTOTYPE, throwaway. Shared by the app and the extension: one fake cloud per domain, persisted as JSON in
// the app-group container. Each file points at an asset for its content, and carries a `mode` that decides how
// the extension answers fetches for it. The Drive-wide knobs decide how much a partial fetch returns and how
// fast, so the run can mimic MEGA's latency and stream rate.
import Foundation

// The bundle ID of the switched-off prototype, which the user already turned on once, so new Drives arrive on.
let appBundleID = "dev.ranokay.kumoproto.switchoff"
let groupID = "2W2K6387KJ.group." + appBundleID
let rootID = "NSFileProviderRootContainerItemIdentifier"
let trashID = "NSFileProviderTrashContainerItemIdentifier"
let extName = "KumoPartialExt"

struct Node: Codable {
    var id: String
    var parent: String
    var name: String
    var folder: Bool
    var gen: Int
    /// Bumped by a new version on the fake MEGA; the item's content version is "v<cver>".
    var cver = 1
    var asset: String?
    var size = 0
    /// How fetches answer for this file: ok, fail:<error>, failonce:<error>, failafter:<MiB>:<error>, hang, stale.
    var mode = "ok"
    /// Keep Downloaded: the item's content policy is downloadEagerlyAndKeepDownloaded.
    var keep = false
}

struct Store: Codable {
    var gen = 1
    var nodes: [String: Node] = [:]
    var tombstones: [String: Int] = [:]
    /// How much a partial fetch returns: exact (the aligned minimal range), ahead:<MiB> (that plus a read-ahead),
    /// chunk:<MiB> (rounded out to chunks of that size), or whole.
    var policy = "exact"
    /// Wait before the first byte of each fetch, in ms, as MEGA's first buffer takes 0.1 to 1 s.
    var latency = 0
    /// Download speed per fetch in MB/s; 0 is unlimited. MEGA streams at about 3.7 MiB/s.
    var rate = 0.0
}

/// The assets live in the extension's Resources; the app reaches them through its PlugIns folder.
var assetsDir: URL {
    let b = Bundle.main.bundleURL
    let ext = b.pathExtension == "appex" ? b : b.appendingPathComponent("Contents/PlugIns/\(extName).appex")
    return ext.appendingPathComponent("Contents/Resources/assets")
}

struct Disk {
    static let lock = NSLock()
    let domain: String

    var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)!
            .appendingPathComponent("PROTOTYPE-fp-partial-wipe-me").appendingPathComponent(domain)
    }
    var stateURL: URL { dir.appendingPathComponent("state.json") }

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
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var seed = Seed()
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
}

func assetSize(_ name: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: assetsDir.appendingPathComponent(name).path))?[.size] as? Int) ?? 0
}

func mib(_ bytes: Int) -> String { String(format: "%.2f MiB", Double(bytes) / 1_048_576) }

struct Seed {
    private var s = Store()

    mutating func run() -> Store {
        // Each video exists twice, so a run can read one copy and keep the other dataless for comparison.
        let videos = folder("Videos", in: rootID)
        for a in ["camera.mov", "web.mp4", "clip.mov"] { file(a, in: videos) }
        let again = folder("Videos again", in: rootID)
        for a in ["camera.mov", "web.mp4", "clip.mov"] { file(a, in: again) }
        // Each file here answers fetches in the way its name says; all hold camera.mov's content.
        let answers = folder("Answers", in: rootID)
        let modes = [
            ("unreachable.mov", "fail:serverUnreachable"), ("not-authenticated.mov", "fail:notAuthenticated"),
            ("quota.mov", "fail:insufficientQuota"), ("cannot-sync.mov", "fail:cannotSynchronize"),
            ("fails-once.mov", "failonce:serverUnreachable"), ("fails-after-64m.mov", "failafter:64:serverUnreachable"),
            ("hangs.mov", "hang"), ("stale.mov", "stale"),
        ]
        for (name, mode) in modes {
            let id = file(name, in: answers, asset: "camera.mov")
            s.nodes[id]?.mode = mode
        }
        let other = folder("Other", in: rootID)
        for a in ["archive.zip", "blob.bin"] { file(a, in: other) }
        return s
    }

    @discardableResult
    private mutating func folder(_ name: String, in parent: String) -> String {
        let id = newID()
        s.nodes[id] = Node(id: id, parent: parent, name: name, folder: true, gen: s.gen)
        return id
    }

    @discardableResult
    private mutating func file(_ name: String, in parent: String, asset: String? = nil) -> String {
        let id = newID()
        let a = asset ?? name
        s.nodes[id] = Node(id: id, parent: parent, name: name, folder: false, gen: s.gen, asset: a, size: assetSize(a))
        return id
    }

    private func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}
