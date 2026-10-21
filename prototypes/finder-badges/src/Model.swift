// PROTOTYPE, throwaway. Shared by the app and the extension: the fake Drive's tree,
// persisted as JSON in the app-group container so marks, links and moves survive the
// extension being stopped between requests.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let appBundleID = "dev.ranokay.kumoproto.badges"
let extBundleID = appBundleID + ".ext"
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
    var variant: String?    // set on the three top-level variant folders
    var marked = false      // Keep Downloaded
    var link = false        // has a public link
    var conflicted = false  // a Conflicted copy
    var versions = 1
    var outgoing = false    // a folder the Account shares with others
    var recovered = false   // the Recovered folder
    var sharedWithMe = false
    var access: String?     // on Shared folder top folders: "r", "rw" or "full"
    var owner: String?      // on Shared folder top folders
    var addedBy: String?
    // Exclusion experiments (EXCLUDED.md)
    var hidden = false      // left out of enumerations, as an ignored cloud item would be
    var excludeLate = false // modifyItem answers excludedFromSync
    var blockUpload = false // modifyItem with contents fails with cannotSynchronize, so the edit stays pending
}

struct Store: Codable {
    var gen = 1
    var nodes: [String: Node] = [:]
    var tombstones: [String: Int] = [:]
    var rulesOn = true
}

/// The prototype's ignore rule: names ending `.tmp`, and folders named `ignored`.
func matchesRule(_ name: String, folder: Bool) -> Bool {
    name.hasSuffix(".tmp") || (folder && name == "ignored")
}

/// What an item inherits from the folders above it.
struct Context {
    var variant: String?
    var shareRoot: Node?    // nearest incoming or outgoing Shared folder, or the item itself
    var inSharedWithMe = false
    var underMark = false   // a folder above is marked
    var inTrash = false
}

enum Disk {
    static let lock = NSLock()
    static var dir: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID)!
            .appendingPathComponent("PROTOTYPE-finder-badges-wipe-me")
    }
    static var stateURL: URL { dir.appendingPathComponent("state.json") }
    static func blob(_ id: String) -> URL { dir.appendingPathComponent("blobs").appendingPathComponent(id) }

    /// Runs `body` on the stored tree under a process-wide lock and saves it afterwards.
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

    /// Replaces the tree with a fresh seed. Generations keep rising and the old items become tombstones,
    /// so Finder's change anchor still sees every difference.
    static func reset() {
        let old = read()
        try? FileManager.default.removeItem(at: dir)
        update { s in
            s.gen = max(s.gen, old.gen) + 1
            for id in s.nodes.keys { s.nodes[id]?.gen = s.gen }
            for id in old.nodes.keys { s.tombstones[id] = s.gen }
        }
    }

    /// Republishes every item, for when the extension's code changes what an item reports.
    static func republish() {
        update { s in for id in Array(s.nodes.keys) { s.touch(id) } }
    }
}

extension Store {
    func context(of id: String) -> Context {
        var c = Context()
        var cur = nodes[id]
        var first = true
        while let n = cur {
            if n.parent == trashID { c.inTrash = true }
            if c.shareRoot == nil, n.access != nil || n.outgoing { c.shareRoot = n }
            if n.sharedWithMe { c.inSharedWithMe = true }
            if !first, n.marked { c.underMark = true }
            if let v = n.variant { c.variant = v }
            first = false
            cur = nodes[n.parent]
        }
        return c
    }

    func children(of id: String) -> [Node] {
        nodes.values.filter { $0.parent == id }.sorted { $0.name < $1.name }
    }

    func descendants(of id: String) -> [Node] {
        children(of: id).flatMap { [$0] + descendants(of: $0.id) }
    }

    /// The item or a folder above it is hidden.
    func isHidden(_ id: String) -> Bool {
        var cur = nodes[id]
        while let n = cur {
            if n.hidden { return true }
            cur = nodes[n.parent]
        }
        return false
    }

    /// The item or a folder above it is being excluded late.
    func isExcludedLate(_ id: String) -> Bool {
        var cur = nodes[id]
        while let n = cur {
            if n.excludeLate { return true }
            cur = nodes[n.parent]
        }
        return false
    }

    /// Resolves a path relative to the Drive's root, such as `X/late-folder`, preferring visible items.
    func node(atPath path: String) -> Node? {
        var cur = rootID
        for part in path.split(separator: "/").map(String.init) {
            let named = children(of: cur).filter { $0.name == part }
            guard let next = named.first(where: { !$0.hidden }) ?? named.first else { return nil }
            cur = next.id
        }
        return nodes[cur]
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

    /// Keep Downloaded on `id`: marks don't nest, so marks inside it are cleared.
    mutating func mark(_ id: String) {
        for d in descendants(of: id) where d.marked { nodes[d.id]?.marked = false; touch(d.id) }
        nodes[id]?.marked = true
        touch(id)
    }
}

/// The sample tree: the same states in each variant folder, so the variants sit side by side.
struct Seed {
    private var s = Store()

    mutating func run() -> Store {
        let variants = [("A", "A · Finder only"), ("B", "B · Kumo badges"), ("C", "C · Words")]
        for (key, title) in variants {
            let v = folder(title, in: rootID) { $0.variant = key }
            let photos = folder("Photos", in: v) { $0.marked = true }
            for i in 1...3 { file("Lisbon 0\(i).jpg", in: photos) }
            file("Taxes 2025.pdf", in: v) { $0.marked = true; $0.link = true }
            file("Invoice 0142.pdf", in: v) { $0.link = true }
            let projects = folder("Projects", in: v) { $0.outgoing = true }
            file("Plan.md", in: projects)
            file("Roadmap.pdf", in: projects)
            file("Report.docx", in: v) { $0.versions = 3 }
            file("Report (Conflicted copy 2026-10-21 1432).docx", in: v) { $0.conflicted = true }
            file("Holiday.mp4", in: v)
            file("Notes.txt", in: v)
            let recovered = folder("Recovered", in: v) { $0.recovered = true }
            let rDesign = folder("Design", in: recovered)
            file("Brief.pdf", in: rDesign)
            let swm = folder("Shared with me", in: v) { $0.sharedWithMe = true }
            let design = folder("Design", in: swm) { $0.access = "r"; $0.owner = "Alice" }
            file("Brief.pdf", in: design) { $0.addedBy = "Alice" }
            file("Logo.png", in: design) { $0.addedBy = "Alice" }
            let uploads = folder("Uploads", in: swm) { $0.access = "rw"; $0.owner = "Bob" }
            file("Read me.txt", in: uploads) { $0.addedBy = "Bob" }
            file("Scan 01.jpg", in: uploads) { $0.addedBy = "Ana" }
            let team = folder("Team", in: swm) { $0.access = "full"; $0.owner = "Carol"; $0.marked = true }
            file("Budget.xlsx", in: team) { $0.addedBy = "Carol"; $0.link = true }
            let minutes = folder("Minutes", in: team) { $0.addedBy = "Dan" }
            file("2026-10-14.md", in: minutes) { $0.addedBy = "Dan" }
        }
        // Exclusion experiments: plain items with full access, no variant decorations.
        let x = folder("X", in: rootID)
        for name in ["late-downloaded.txt", "late-placeholder.txt", "hide-placeholder.txt", "hide-downloaded.txt", "hide-edited.txt"] {
            file(name, in: x)
        }
        let lateFolder = folder("late-folder", in: x)
        file("downloaded.txt", in: lateFolder)
        file("placeholder.txt", in: lateFolder)
        return s
    }

    @discardableResult
    private mutating func folder(_ name: String, in parent: String, _ edit: (inout Node) -> Void = { _ in }) -> String {
        add(name, in: parent, folder: true, edit)
    }

    @discardableResult
    private mutating func file(_ name: String, in parent: String, _ edit: (inout Node) -> Void = { _ in }) -> String {
        add(name, in: parent, folder: false, edit)
    }

    private mutating func add(_ name: String, in parent: String, folder: Bool, _ edit: (inout Node) -> Void) -> String {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        var n = Node(id: id, parent: parent, name: name, folder: folder, gen: s.gen)
        edit(&n)
        if !folder {
            let data = sampleContent(name)
            try? data.write(to: Disk.blob(id))
            n.size = data.count
        }
        s.nodes[id] = n
        return id
    }
}

func sampleContent(_ name: String) -> Data {
    let ext = (name as NSString).pathExtension.lowercased()
    switch ext {
    case "jpg", "png": return sampleImage(seed: name, type: ext == "png" ? UTType.png : UTType.jpeg)
    case "mp4": return Data((0..<4_000_000).map { UInt8(truncatingIfNeeded: $0 &* 2654435761) })
    case "txt", "md": return Data("\(name)\n\nSample text for the Kumo badges prototype.\n".utf8)
    default: return Data((0..<120_000).map { UInt8(truncatingIfNeeded: $0 &* 40503) })
    }
}

/// A gradient picture, so downloaded images get real Finder thumbnails under their badges.
func sampleImage(seed: String, type: UTType) -> Data {
    let w = 640, h = 480
    let hue = CGFloat(abs(seed.hashValue % 360)) / 360
    let space = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    func color(_ h: CGFloat, _ b: CGFloat) -> CGColor {
        // HSB to RGB with full saturation is enough for a placeholder picture.
        let i = Int(h * 6) % 6, f = h * 6 - CGFloat(Int(h * 6)), q = b * (1 - f), t = b * f
        let (r, g, bl): (CGFloat, CGFloat, CGFloat) = [(b, t, 0), (q, b, 0), (0, b, t), (0, q, b), (t, 0, b), (b, 0, q)][i]
        return CGColor(red: r, green: g, blue: bl, alpha: 1)
    }
    let gradient = CGGradient(colorsSpace: space, colors: [color(hue, 0.95), color((hue + 0.15).truncatingRemainder(dividingBy: 1), 0.45)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}
