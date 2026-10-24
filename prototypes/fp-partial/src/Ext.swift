// PROTOTYPE, throwaway. A replicated File Provider over the fake clouds in Model.swift that implements
// NSFileProviderPartialContentFetching and logs every call: which range the system asked for, with what
// alignment and options, for which app, what the extension returned, how long it took, how many fetches ran at
// once, and what the system cancelled. It also logs every change to the materialized set.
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
    var contentPolicy: NSFileProviderContentPolicy { node.keep ? .downloadEagerlyAndKeepDownloaded : .inherited }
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
    case "versionNoLongerAvailable": return NSFileProviderError(.versionNoLongerAvailable) as NSError
    case "noPermission": return NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
    default: return NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError)
    }
}

func ms(since t: Date) -> Int { Int(Date().timeIntervalSince(t) * 1000) }
func describe(_ r: NSRange) -> String { "\(r.location)+\(r.length) (\(mib(r.location))+\(mib(r.length)))" }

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
        let names = changed.map { "\($0.name) v\($0.cver)\($0.keep ? " keep" : "")" }.joined(separator: ", ")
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

/// Counts fetches in flight across the extension, to see how many the system runs at once.
final class Flight: @unchecked Sendable {
    static let shared = Flight()
    private let lock = NSLock()
    private var count = 0
    private var serial = 0
    func start() -> (Int, Int) { lock.lock(); defer { lock.unlock() }; count += 1; serial += 1; return (serial, count) }
    func end() -> Int { lock.lock(); defer { lock.unlock() }; count -= 1; return count }
}

/// Simulates Kumo's app reading ahead with the SDK, for the stream policy. Each file has up to 4 contiguous regions
/// [start, frontier), one per reader, each growing at the Drive's rate toward a target `window` bytes past the last
/// range asked for in it. A range in no region starts a new one there after the Drive's latency, replacing the
/// region used least recently.
final class Prefetch: @unchecked Sendable {
    static let shared = Prefetch()
    private let lock = NSLock()
    private struct Region { var start: Int; var frontier: Double; var target: Int; var tick: Date; var used: Date }
    private var regions: [String: [Region]] = [:]

    private func advance(_ r: inout Region, rate: Double) {
        let now = Date()
        guard now > r.tick else { return }
        r.frontier = rate > 0 ? min(Double(r.target), r.frontier + rate * 1_000_000 * now.timeIntervalSince(r.tick)) : Double(r.target)
        r.tick = now
    }

    /// Waits until `asked` is in, and returns the end of its region then, and whether the call started a new region.
    func serve(_ key: String, asked: NSRange, size: Int, window: Int, rate: Double, latency: Int, cancelled: () -> Bool) -> (Int, Bool)? {
        let a = asked.location, b = min(size, asked.location + asked.length)
        lock.lock()
        var list = regions[key] ?? []
        for i in list.indices { advance(&list[i], rate: rate) }
        var index = list.firstIndex { a >= $0.start && a <= Int($0.frontier) + (1 << 20) }
        let fresh = index == nil
        if let i = index {
            list[i].target = max(list[i].target, min(size, b + window)); list[i].used = Date()
        } else {
            if list.count >= 4, let oldest = list.indices.min(by: { list[$0].used < list[$1].used }) { list.remove(at: oldest) }
            let start = a / 65536 * 65536
            list.append(Region(start: start, frontier: Double(start), target: min(size, b + window),
                               tick: Date().addingTimeInterval(Double(latency) / 1000), used: Date()))
            index = list.count - 1
        }
        regions[key] = list
        let mine = list[index!].start
        lock.unlock()
        while true {
            if cancelled() { return nil }
            lock.lock()
            guard var all = regions[key], let i = all.firstIndex(where: { $0.start == mine }) else { lock.unlock(); return nil }
            advance(&all[i], rate: rate); regions[key] = all
            let frontier = Int(all[i].frontier)
            lock.unlock()
            if frontier >= b { return (frontier, fresh) }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
}

/// Collects the materialized set as the system reports it.
final class MaterializedObserver: NSObject, NSFileProviderEnumerationObserver {
    var names: [String] = []
    let done: ([String]) -> Void
    init(done: @escaping ([String]) -> Void) { self.done = done }
    func didEnumerate(_ updatedItems: [NSFileProviderItemProtocol]) { names += updatedItems.map { $0.filename } }
    func finishEnumerating(upTo nextPage: NSFileProviderPage?) { done(names) }
    func finishEnumeratingWithError(_ error: Error) { done(names + ["(error \((error as NSError).code))"]) }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension, NSFileProviderPartialContentFetching {
    let domain: NSFileProviderDomain
    let disk: Disk
    var id: String { disk.domain }
    let queue = DispatchQueue(label: "work", attributes: .concurrent)

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        self.disk = Disk(domain: domain.identifier.rawValue)
        super.init()
        log.notice("[\(self.id, privacy: .public)] init pid \(getpid()) userEnabled \(domain.userEnabled)")
    }
    func invalidate() { log.notice("[\(self.id, privacy: .public)] invalidate") }

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    func materializedItemsDidChange(completionHandler: @escaping () -> Void) {
        guard let manager else { completionHandler(); return }
        let enumerator = manager.enumeratorForMaterializedItems()
        let observer = MaterializedObserver { names in
            log.notice("[\(self.id, privacy: .public)] materializedItemsDidChange: \(names.count) [\(names.joined(separator: ", "), privacy: .public)]")
            completionHandler()
        }
        enumerator.enumerateItems(for: observer, startingAt: NSFileProviderPage(NSFileProviderPage.initialPageSortedByName as Data))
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

    private func who(_ request: NSFileProviderRequest) -> String {
        "app \(request.requestingExecutable?.lastPathComponent ?? "?") viewer \(request.isFileViewerRequest) system \(request.isSystemRequest)"
    }

    private func versionNote(_ requested: NSFileProviderItemVersion?, _ n: Node) -> String {
        guard let requested else { return "version nil" }
        let asked = String(decoding: requested.contentVersion, as: UTF8.self)
        return asked == "v\(n.cver)" ? "version \(asked)" : "version \(asked) but current v\(n.cver)"
    }

    /// The error a file's mode gives for a fetch of `range`, if any. failonce switches the file back to ok.
    private func failure(_ n: Node, _ range: NSRange) -> NSError? {
        let parts = n.mode.split(separator: ":").map(String.init)
        switch parts.first {
        case "fail": return fpError(parts[1])
        case "stale": return fpError("versionNoLongerAvailable")
        case "failonce":
            disk.update { $0.nodes[n.id]?.mode = "ok" }
            return fpError(parts[1])
        case "failafter" where range.location + range.length > (Int(parts[1]) ?? 0) << 20: return fpError(parts[2])
        default: return nil
        }
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = disk.read()
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, n.asset != nil else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        let (serial, inflight) = Flight.shared.start()
        log.notice("[\(self.id, privacy: .public)] #\(serial) fetchContents \(s.path(of: n.id), privacy: .public) \(mib(n.size), privacy: .public) \(self.versionNote(requestedVersion, n), privacy: .public) \(self.who(request), privacy: .public) inflight \(inflight)")
        let range = NSRange(location: 0, length: n.size)
        if let e = failure(n, range) {
            let left = Flight.shared.end()
            log.notice("[\(self.id, privacy: .public)] #\(serial) fetchContents refused with \(e.domain, privacy: .public) \(e.code) inflight \(left)")
            completionHandler(nil, nil, e); return Progress()
        }
        return copy(n, serial: serial, label: s.path(of: n.id), rate: s.rate, latency: s.latency, range: { _ in range }) { url, _, error in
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
        let (serial, inflight) = Flight.shared.start()
        let range = plan(requestedRange, alignment, n.size, s.policy)
        let strict = options.contains(.strictVersioning)
        log.notice("[\(self.id, privacy: .public)] #\(serial) fetchPartialContents \(s.path(of: n.id), privacy: .public) of \(mib(n.size), privacy: .public): asked \(describe(requestedRange), privacy: .public) align \(alignment) strict \(strict) \(self.versionNote(requestedVersion, n), privacy: .public) → \(describe(range), privacy: .public) policy \(s.policy, privacy: .public) \(self.who(request), privacy: .public) inflight \(inflight)")
        let asked = String(decoding: requestedVersion.contentVersion, as: UTF8.self)
        if let e = failure(n, range) ?? (strict && asked != "v\(n.cver)" ? fpError("versionNoLongerAvailable") : nil) {
            let left = Flight.shared.end()
            log.notice("[\(self.id, privacy: .public)] #\(serial) refused with \(e.domain, privacy: .public) \(e.code) inflight \(left)")
            completionHandler(nil, nil, NSRange(), [], e); return Progress()
        }
        if s.policy.hasPrefix("stream") {
            let window = (Int(s.policy.split(separator: ":").last ?? "") ?? 16) << 20
            let key = "\(n.id) v\(n.cver)", rate = s.rate, latency = s.latency
            return copy(n, serial: serial, label: s.path(of: n.id), rate: 0, latency: 0, range: { once in
                guard let (frontier, fresh) = Prefetch.shared.serve(key, asked: requestedRange, size: n.size, window: window,
                                                                     rate: rate, latency: latency, cancelled: { once.isDone }) else { return nil }
                let end = requestedRange.location + requestedRange.length
                let hi = frontier >= n.size ? n.size : max((end + alignment - 1) / alignment * alignment, frontier / alignment * alignment)
                let lo = requestedRange.location / alignment * alignment
                let r = NSRange(location: lo, length: min(hi, n.size) - lo)
                log.notice("[\(self.id, privacy: .public)] #\(serial) stream \(fresh ? "new region" : "cached", privacy: .public) returns \(describe(r), privacy: .public)")
                return r
            }) { url, r, error in
                completionHandler(url, url == nil ? nil : Item(n), r, [], error)
            }
        }
        return copy(n, serial: serial, label: s.path(of: n.id), rate: s.rate, latency: s.latency, range: { _ in range }) { url, r, error in
            completionHandler(url, url == nil ? nil : Item(n), r, [], error)
        }
    }

    /// The range a partial fetch returns under the Drive's policy, aligned and clamped to the file.
    private func plan(_ asked: NSRange, _ align: Int, _ size: Int, _ policy: String) -> NSRange {
        func up(_ x: Int, _ a: Int) -> Int { (x + a - 1) / a * a }
        let end = asked.location + asked.length
        var lo = asked.location / align * align
        var hi = up(end, align)
        let parts = policy.split(separator: ":")
        let n = parts.count > 1 ? (Int(parts[1]) ?? 0) << 20 : 0
        switch parts.first {
        case "whole": lo = 0; hi = size
        case "ahead": hi = up(end + n, align)
        case "chunk":
            let c = up(max(n, align), align)
            lo = asked.location / c * c; hi = up(end, c)
        default: break
        }
        hi = min(hi, size)
        // A read past the end still arrives here; answer with the file's last aligned block instead of nothing.
        if lo >= hi { lo = max(0, (size - 1) / align * align); hi = size }
        return NSRange(location: lo, length: max(0, hi - lo))
    }

    /// Writes a range of the node's asset at its own offset in a temporary file, after a latency and at a rate.
    /// The range is decided on the worker queue, so the stream policy can wait for it; nil means cancelled.
    /// A file in hang mode never finishes until the system cancels it.
    private func copy(_ n: Node, serial: Int, label: String, rate: Double, latency: Int, range decide: @escaping (Once) -> NSRange?,
                      done: @escaping (URL?, NSRange, Error?) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 100)
        let once = Once(), start = Date()
        let hang = n.mode == "hang"
        progress.cancellationHandler = {
            once.run {
                let left = Flight.shared.end()
                log.notice("[\(self.id, privacy: .public)] #\(serial) \(label, privacy: .public) cancelled after \(ms(since: start)) ms at \(mib(Int(progress.completedUnitCount)), privacy: .public) inflight \(left)")
                done(nil, NSRange(), NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            }
        }
        if hang { return progress }
        queue.async {
            do {
                guard let range = decide(once) else { return }
                progress.totalUnitCount = Int64(range.length)
                if latency > 0 { Thread.sleep(forTimeInterval: Double(latency) / 1000) }
                guard let manager = self.manager else { throw NSFileProviderError(.serverUnreachable) }
                let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                let src = try FileHandle(forReadingFrom: assetsDir.appendingPathComponent(n.asset ?? ""))
                let dst = try FileHandle(forWritingTo: url)
                try src.seek(toOffset: UInt64(range.location)); try dst.seek(toOffset: UInt64(range.location))
                var left = range.length
                let chunk = 256 << 10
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
                    let inflight = Flight.shared.end()
                    log.notice("[\(self.id, privacy: .public)] #\(serial) \(label, privacy: .public) \(describe(range), privacy: .public) done after \(ms(since: start)) ms inflight \(inflight)")
                    done(url, range, nil)
                }
            } catch {
                once.run {
                    _ = Flight.shared.end()
                    log.notice("[\(self.id, privacy: .public)] #\(serial) \(label, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                    done(nil, NSRange(), error)
                }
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
        log.notice("[\(self.id, privacy: .public)] modifyItem \(item.filename, privacy: .public) fields \(changedFields.rawValue) contents \(newContents != nil) accepted unchanged")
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
