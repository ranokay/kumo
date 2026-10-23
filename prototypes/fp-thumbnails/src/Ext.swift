// PROTOTYPE, throwaway. A replicated File Provider over the fake clouds in Model.swift that implements
// NSFileProviderThumbnailing and NSFileProviderPartialContentFetching, and logs every call: which items each
// fetchThumbnails batch names, at what size, what it returned, and what the system cancelled.
import FileProvider
import UniformTypeIdentifiers
import os

let log = Logger(subsystem: appBundleID, category: "ext")
let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

func typeOf(_ n: Node) -> UTType {
    n.folder ? .folder : UTType(filenameExtension: (n.name as NSString).pathExtension) ?? .data
}

final class Item: NSObject, NSFileProviderItem {
    let node: Node
    init(_ node: Node) { self.node = node }

    static let root = Node(id: rootID, parent: rootID, name: "Kumo", folder: true, gen: 1)
    static let trash = Node(id: trashID, parent: rootID, name: "Trash", folder: true, gen: 1)

    var itemIdentifier: NSFileProviderItemIdentifier { .init(node.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .init(node.parent) }
    var filename: String { node.name }
    var contentType: UTType { typeOf(node) }
    var documentSize: NSNumber? { node.folder ? nil : NSNumber(value: node.size) }
    var creationDate: Date? { fixedDate }
    var contentModificationDate: Date? { fixedDate.addingTimeInterval(Double(node.cver)) }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("v\(node.cver)".utf8), metadataVersion: Data("\(node.gen)".utf8))
    }
    var capabilities: NSFileProviderItemCapabilities {
        var c: NSFileProviderItemCapabilities = [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting, .allowsEvicting]
        if node.folder { c.formUnion([.allowsContentEnumerating, .allowsAddingSubItems]) }
        return c
    }
}

func makeItem(_ id: String, _ s: Store) -> Item? {
    switch id {
    case rootID: return Item(Item.root)
    case trashID: return Item(Item.trash)
    default: return s.nodes[id].map { Item($0) }
    }
}

func anchor(_ gen: Int) -> NSFileProviderSyncAnchor { NSFileProviderSyncAnchor(Data("\(gen)".utf8)) }
func offset(_ page: NSFileProviderPage?) -> Int {
    guard let page else { return 0 }
    return Int(String(decoding: page.rawValue, as: UTF8.self)) ?? 0
}
func page(_ offset: Int) -> NSFileProviderPage { NSFileProviderPage(Data("\(offset)".utf8)) }

func fpError(_ name: String) -> NSError {
    switch name {
    case "serverUnreachable": return NSFileProviderError(.serverUnreachable) as NSError
    case "notAuthenticated": return NSFileProviderError(.notAuthenticated) as NSError
    case "insufficientQuota": return NSFileProviderError(.insufficientQuota) as NSError
    case "cannotSynchronize": return NSFileProviderError(.cannotSynchronize) as NSError
    case "noSuchItem": return NSFileProviderError(.noSuchItem) as NSError
    default: return NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
    }
}

func ms(since t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: String
    let disk: Disk
    init(_ container: NSFileProviderItemIdentifier, _ disk: Disk) { self.container = container.rawValue; self.disk = disk }
    var isWorkingSet: Bool { container == NSFileProviderItemIdentifier.workingSet.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt startPage: NSFileProviderPage) {
        let s = disk.read()
        let all = isWorkingSet ? s.nodes.values.sorted { $0.id < $1.id } : s.children(of: container)
        let from = offset(startPage) // The system's initial pages are not numbers and read as 0.
        let batch = Array(all.dropFirst(from).prefix(1000))
        log.notice("[\(self.disk.domain, privacy: .public)] enumerateItems \(self.label, privacy: .public) from \(from): \(batch.count) of \(all.count)")
        observer.didEnumerate(batch.map { Item($0) })
        observer.finishEnumerating(upTo: from + batch.count < all.count ? page(from + batch.count) : nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let s = disk.read()
        let since = Int(String(decoding: syncAnchor.rawValue, as: UTF8.self)) ?? 0
        let changed = s.nodes.values.filter { $0.gen > since && (isWorkingSet || $0.parent == container) }
        if !changed.isEmpty { observer.didUpdate(changed.map { Item($0) }) }
        let gone = s.tombstones.filter { $0.value > since }.map { NSFileProviderItemIdentifier($0.key) }
        if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone) }
        let names = changed.map { "\($0.name) v\($0.cver)" }.joined(separator: ", ")
        log.notice("[\(self.disk.domain, privacy: .public)] enumerateChanges \(self.label, privacy: .public) since \(since): updated [\(names, privacy: .public)], deleted \(gone.count)")
        observer.finishEnumeratingChanges(upTo: anchor(s.gen), moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(anchor(disk.read().gen))
    }

    private var label: String {
        if isWorkingSet { return "workingSet" }
        if container == rootID { return "root" }
        if container == trashID { return "trash" }
        let s = disk.read()
        return s.nodes[container].map { s.path(of: $0.id) } ?? container
    }
}

/// Calls a completion handler once, whichever of the normal end and a cancellation comes first.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    var isDone: Bool { lock.lock(); defer { lock.unlock() }; return done }
    func run(_ body: () -> Void) {
        lock.lock()
        if done { lock.unlock(); return }
        done = true
        lock.unlock()
        body()
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension, NSFileProviderThumbnailing, NSFileProviderPartialContentFetching {
    let domain: NSFileProviderDomain
    let disk: Disk
    var id: String { disk.domain }
    let queue = DispatchQueue(label: "work", attributes: .concurrent)
    static var batches = 0

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        self.disk = Disk(domain: domain.identifier.rawValue)
        super.init()
        log.notice("[\(self.id, privacy: .public)] init pid \(getpid()) userEnabled \(domain.userEnabled)")
    }
    func invalidate() { log.notice("[\(self.id, privacy: .public)] invalidate") }

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    // MARK: Thumbnails

    func fetchThumbnails(for itemIdentifiers: [NSFileProviderItemIdentifier], requestedSize size: CGSize,
                         perThumbnailCompletionHandler: @escaping (NSFileProviderItemIdentifier, Data?, Error?) -> Void,
                         completionHandler: @escaping (Error?) -> Void) -> Progress {
        Ext.batches += 1
        let batch = Ext.batches, start = Date(), s = disk.read()
        let names = itemIdentifiers.map { s.nodes[$0.rawValue].map { s.path(of: $0.id) + " v\($0.cver)" } ?? $0.rawValue }
        log.notice("[\(self.id, privacy: .public)] thumbs #\(batch) size \(Int(size.width))x\(Int(size.height)) count \(itemIdentifiers.count): \(names.joined(separator: ", "), privacy: .public)")
        let progress = Progress(totalUnitCount: Int64(itemIdentifiers.count))
        let once = Once()
        progress.cancellationHandler = {
            once.run {
                log.notice("[\(self.id, privacy: .public)] thumbs #\(batch) cancelled after \(ms(since: start)) ms, \(progress.completedUnitCount) of \(itemIdentifiers.count) answered")
                completionHandler(NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            }
        }
        if let g = itemIdentifiers.compactMap({ s.nodes[$0.rawValue]?.mode }).first(where: { $0.hasPrefix("global:") }) {
            queue.asyncAfter(deadline: .now() + 0.1) {
                once.run {
                    log.notice("[\(self.id, privacy: .public)] thumbs #\(batch) global error \(g, privacy: .public), no item answered")
                    completionHandler(fpError(String(g.dropFirst(7))))
                }
            }
            return progress
        }
        let group = DispatchGroup()
        for ident in itemIdentifiers {
            let node = s.nodes[ident.rawValue]
            let mode = node?.mode ?? "ok"
            group.enter()
            if mode == "hang" { continue } // holds the batch open until the system cancels it
            let delay = mode.hasPrefix("delay:") ? Double(mode.dropFirst(6)) ?? 0 : 0
            queue.asyncAfter(deadline: .now() + delay) {
                defer { group.leave() }
                if once.isDone { return }
                let (data, error, what) = self.answer(node, size, s)
                perThumbnailCompletionHandler(ident, data, error)
                progress.completedUnitCount += 1
                log.notice("[\(self.id, privacy: .public)] thumbs #\(batch) \(node.map { s.path(of: $0.id) } ?? ident.rawValue, privacy: .public) → \(what, privacy: .public) after \(ms(since: start)) ms")
            }
        }
        group.notify(queue: queue) {
            once.run {
                log.notice("[\(self.id, privacy: .public)] thumbs #\(batch) done after \(ms(since: start)) ms")
                completionHandler(nil)
            }
        }
        return progress
    }

    private func answer(_ node: Node?, _ size: CGSize, _ s: Store) -> (Data?, Error?, String) {
        guard let node else { return (nil, fpError("noSuchItem"), "noSuchItem") }
        if node.mode == "nil" { return (nil, nil, "nil (no thumbnail)") }
        if node.mode.hasPrefix("error:") {
            let e = fpError(String(node.mode.dropFirst(6)))
            return (nil, e, "error \(e.domain) \(e.code)")
        }
        let side = max(size.width, size.height)
        let wantThumb: Bool
        switch s.policy {
        case "thumb": wantThumb = true
        case "preview": wantThumb = false
        default: wantThumb = side <= CGFloat(Double(s.policy.dropFirst(7)) ?? 256)
        }
        // Falls back to the other image when MEGA holds only one.
        guard let file = wantThumb ? (node.thumb ?? node.preview) : (node.preview ?? node.thumb),
              var data = try? Data(contentsOf: assetsDir.appendingPathComponent(file)) else {
            return (nil, nil, "nil (MEGA holds no image)")
        }
        if s.pad, data.count % 16 != 0 { data.append(Data(count: 16 - data.count % 16)) }
        return (data, nil, "\(file) \(data.count) B")
    }

    // MARK: Contents

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        if let item = makeItem(identifier.rawValue, disk.read()) {
            completionHandler(item, nil)
        } else {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = disk.read()
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, n.asset != nil else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        log.notice("[\(self.id, privacy: .public)] fetchContents \(s.path(of: n.id), privacy: .public) \(n.size) B viewer \(request.isFileViewerRequest) system \(request.isSystemRequest) app \(request.requestingExecutable?.lastPathComponent ?? "?", privacy: .public)")
        return copy(n, range: NSRange(location: 0, length: n.size), rate: s.rate) { url, error in
            completionHandler(url, url == nil ? nil : Item(n), error)
        }
    }

    func fetchPartialContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion,
                              request: NSFileProviderRequest, minimalRange requestedRange: NSRange, aligningTo alignment: Int,
                              options: NSFileProviderFetchContentsOptions = [],
                              completionHandler: @escaping (URL?, NSFileProviderItem?, NSRange, NSFileProviderMaterializationFlags, Error?) -> Void) -> Progress {
        let s = disk.read()
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder else {
            completionHandler(nil, nil, NSRange(), [], NSFileProviderError(.noSuchItem)); return Progress()
        }
        let lo = requestedRange.location / alignment * alignment
        let hi = min(n.size, (requestedRange.location + requestedRange.length + alignment - 1) / alignment * alignment)
        let range = NSRange(location: lo, length: hi - lo)
        log.notice("[\(self.id, privacy: .public)] fetchPartialContents \(s.path(of: n.id), privacy: .public) of \(n.size) B: asked \(requestedRange.location)+\(requestedRange.length) align \(alignment) → \(range.location)+\(range.length) viewer \(request.isFileViewerRequest) app \(request.requestingExecutable?.lastPathComponent ?? "?", privacy: .public)")
        return copy(n, range: range, rate: s.rate) { url, error in
            completionHandler(url, url == nil ? nil : Item(n), range, [], error)
        }
    }

    /// Writes `range` of the node's asset at its own offset in a temporary file, at `rate` MB/s.
    private func copy(_ n: Node, range: NSRange, rate: Double, done: @escaping (URL?, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: Int64(range.length))
        let once = Once(), start = Date(), label = disk.read().path(of: n.id)
        progress.cancellationHandler = {
            once.run {
                log.notice("[\(self.id, privacy: .public)] download \(label, privacy: .public) cancelled after \(ms(since: start)) ms at \(progress.completedUnitCount) B")
                done(nil, NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            }
        }
        queue.async {
            do {
                guard let manager = self.manager else { throw NSFileProviderError(.serverUnreachable) }
                let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                let src = try FileHandle(forReadingFrom: assetsDir.appendingPathComponent(n.asset ?? ""))
                let dst = try FileHandle(forWritingTo: url)
                try src.seek(toOffset: UInt64(range.location)); try dst.seek(toOffset: UInt64(range.location))
                var left = range.length
                let chunk = 1 << 20
                while left > 0 {
                    if once.isDone { return }
                    let data = try src.read(upToCount: min(chunk, left)) ?? Data()
                    if data.isEmpty { break }
                    try dst.write(contentsOf: data)
                    left -= data.count
                    progress.completedUnitCount += Int64(data.count)
                    if rate > 0 { Thread.sleep(forTimeInterval: Double(data.count) / (rate * 1_000_000)) }
                }
                try dst.close(); try src.close()
                once.run {
                    log.notice("[\(self.id, privacy: .public)] download \(label, privacy: .public) \(range.location)+\(range.length) done after \(ms(since: start)) ms")
                    done(url, nil)
                }
            } catch {
                once.run { done(nil, error) }
            }
        }
        return progress
    }

    // Changes from Finder are refused or accepted unchanged; the run makes its changes on the cloud side.
    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        log.notice("[\(self.id, privacy: .public)] createItem \(itemTemplate.filename, privacy: .public) refused")
        completionHandler(nil, [], false, NSFileProviderError(.cannotSynchronize))
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        log.notice("[\(self.id, privacy: .public)] modifyItem \(item.filename, privacy: .public) fields \(changedFields.rawValue) accepted unchanged")
        completionHandler(makeItem(item.itemIdentifier.rawValue, disk.read()), [], false, nil)
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        log.notice("[\(self.id, privacy: .public)] deleteItem \(identifier.rawValue, privacy: .public) refused")
        completionHandler(NSFileProviderError(.cannotSynchronize))
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier, disk)
    }
}
