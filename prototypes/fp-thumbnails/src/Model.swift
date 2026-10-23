// PROTOTYPE, throwaway. Shared by the app and the extension: one fake cloud per domain, persisted as JSON in
// the app-group container. Each file points at an asset for its content and at the images MEGA would hold
// for it, and carries a `mode` that decides how the extension answers fetchThumbnails for it.
import Foundation

// The bundle ID of the switched-off prototype, which the user already turned on once, so new Drives arrive on.
let appBundleID = "dev.ranokay.kumoproto.switchoff"
let groupID = "2W2K6387KJ.group." + appBundleID
let rootID = "NSFileProviderRootContainerItemIdentifier"
let trashID = "NSFileProviderTrashContainerItemIdentifier"
let extName = "KumoThumbExt"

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
    /// File names of MEGA's images in the assets folder, or nil when MEGA holds none.
    var thumb: String?
    var preview: String?
    /// How fetchThumbnails answers for this item: ok, nil, error:<name>, delay:<seconds>, hang, global:<name>.
    var mode = "ok"
}

struct Store: Codable {
    var gen = 1
    var nodes: [String: Node] = [:]
    var tombstones: [String: Int] = [:]
    /// Which MEGA image the extension returns: thumb, preview, or bysize:<px> (thumb up to px, else preview).
    var policy = "bysize:256"
    /// Pads each image with zeros to a multiple of 16 bytes, as the SDK's getThumbnail leaves it.
    var pad = true
    /// Download speed for fetchContents and fetchPartialContents in MB/s; 0 is unlimited.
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
            .appendingPathComponent("PROTOTYPE-fp-thumbnails-wipe-me").appendingPathComponent(domain)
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

/// The asset's MEGA images by naming convention: <base>.thumb.<ext> and <base>.preview.<ext>.
func images(of asset: String) -> (String?, String?) {
    let base = (asset as NSString).deletingPathExtension
    func find(_ kind: String) -> String? {
        for ext in ["jpg", "png", "webp"] where FileManager.default.fileExists(atPath: assetsDir.appendingPathComponent("\(base).\(kind).\(ext)").path) {
            return "\(base).\(kind).\(ext)"
        }
        return nil
    }
    return (find("thumb"), find("preview"))
}

struct Seed {
    private var s = Store()

    mutating func run() -> Store {
        let photos = folder("Photos", in: rootID)
        for i in 1...24 { file(String(format: "photo-%02d.jpg", i), in: photos) }
        file("portrait.jpg", in: photos)

        let formats = folder("Formats", in: rootID)
        for a in ["alpha.png", "webclient.jpg", "photo.heic", "paper.pdf", "clip.mov", "notes.txt", "report.docx"] { file(a, in: formats) }
        let thumbOnly = file("thumb-only.jpg", in: formats); s.nodes[thumbOnly]?.preview = nil
        let previewOnly = file("preview-only.jpg", in: formats); s.nodes[previewOnly]?.thumb = nil
        let neither = file("neither.jpg", in: formats); s.nodes[neither]?.thumb = nil; s.nodes[neither]?.preview = nil

        // Each file here answers fetchThumbnails in the way its name says.
        let answers = folder("Answers", in: rootID)
        let modes = [
            ("no-thumbnail.jpg", "nil"), ("unreachable.jpg", "error:serverUnreachable"),
            ("not-authenticated.jpg", "error:notAuthenticated"), ("quota.jpg", "error:insufficientQuota"),
            ("cannot-sync.jpg", "error:cannotSynchronize"), ("cocoa-error.jpg", "error:cocoa"),
            ("slow-5s.jpg", "delay:5"), ("slow-40s.jpg", "delay:40"), ("hang.jpg", "hang"),
        ]
        for (i, (name, mode)) in modes.enumerated() {
            let id = file(name, in: answers, asset: String(format: "photo-%02d.jpg", i + 1))
            s.nodes[id]?.mode = mode
        }
        // A batch containing one of these ends with a global error before answering any thumbnail.
        let global = folder("Global error", in: rootID)
        for i in 1...4 {
            let id = file(String(format: "global-%02d.jpg", i), in: global, asset: String(format: "photo-%02d.jpg", i + 10))
            s.nodes[id]?.mode = "global:serverUnreachable"
        }

        let big = folder("Big", in: rootID)
        for a in ["big-photo.jpg", "big-movie.mp4", "paper.pdf"] { file(a, in: big) }

        // 400 photos, to see batch sizes and what scrolling cancels.
        let many = folder("Many", in: rootID)
        for i in 1...400 { file(String(format: "many-%03d.jpg", i), in: many, asset: String(format: "photo-%02d.jpg", (i - 1) % 24 + 1)) }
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
        let (t, p) = images(of: a)
        s.nodes[id] = Node(id: id, parent: parent, name: name, folder: false, gen: s.gen, asset: a, size: assetSize(a), thumb: t, preview: p)
        return id
    }

    private func newID() -> String { String(UUID().uuidString.prefix(8)).lowercased() }
}
