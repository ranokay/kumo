// PROTOTYPE, throwaway. A replicated File Provider over the fake clouds in Model.swift. The working set reports
// every item except those under `Beyond/`, as Kumo's whole-Account working set would leave out Ignored items.
// The extension also answers NSFileProviderSearching and logs each query, so the run shows which UI calls it.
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
    /// Set on the root of Drive `c` only, to try macOS 27's eager namespace policy on the whole tree.
    let eager: Bool
    init(_ node: Node, eager: Bool = false) { self.node = node; self.eager = eager }

    @available(macOS 27.0, *)
    var namespacePolicy: NSFileProviderNamespacePolicy { eager ? .materializeEagerly : (node.id == rootID ? .materializeLazily : .inherited) }

    static let root = Node(id: rootID, parent: rootID, name: "Kumo", folder: true, gen: 1)
    static let trash = Node(id: trashID, parent: rootID, name: "Trash", folder: true, gen: 1)

    var itemIdentifier: NSFileProviderItemIdentifier { .init(node.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .init(node.parent) }
    var filename: String { node.name }
    var contentType: UTType { typeOf(node) }
    var documentSize: NSNumber? { node.folder ? nil : NSNumber(value: node.size) }
    var creationDate: Date? { fixedDate }
    var contentModificationDate: Date? { fixedDate }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("1".utf8), metadataVersion: Data("\(node.gen)".utf8))
    }
    var capabilities: NSFileProviderItemCapabilities {
        var c: NSFileProviderItemCapabilities = [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting, .allowsEvicting]
        if node.folder { c.formUnion([.allowsContentEnumerating, .allowsAddingSubItems]) }
        return c
    }
}

final class Result: NSObject, NSFileProviderSearchResult {
    let node: Node
    init(_ node: Node) { self.node = node }
    var itemIdentifier: NSFileProviderItemIdentifier { .init(node.id) }
    var filename: String { node.name }
    var creationDate: Date? { fixedDate }
    var contentModificationDate: Date? { fixedDate }
    var lastUsedDate: Date? { nil }
    var contentType: UTType { typeOf(node) }
    var documentSize: NSNumber? { node.folder ? nil : NSNumber(value: node.size) }
}

func makeItem(_ id: String, _ s: Store, domain: String = "") -> Item? {
    switch id {
    case rootID: return Item(Item.root, eager: domain == "c" || domain == "d")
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

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: String
    let disk: Disk
    init(_ container: NSFileProviderItemIdentifier, _ disk: Disk) { self.container = container.rawValue; self.disk = disk }
    var isWorkingSet: Bool { container == NSFileProviderItemIdentifier.workingSet.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt startPage: NSFileProviderPage) {
        let s = disk.read()
        let all = isWorkingSet ? s.nodes.values.filter { s.inWorkingSet($0) }.sorted { $0.id < $1.id } : s.children(of: container)
        let from = offset(startPage) // The system's initial pages are not numbers and read as 0.
        let batch = Array(all.dropFirst(from).prefix(1000))
        log.notice("[\(self.disk.domain, privacy: .public)] enumerateItems \(self.label, privacy: .public) from \(from): \(batch.count) of \(all.count)")
        observer.didEnumerate(batch.map { Item($0) })
        observer.finishEnumerating(upTo: from + batch.count < all.count ? page(from + batch.count) : nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let s = disk.read()
        let since = Int(String(decoding: syncAnchor.rawValue, as: UTF8.self)) ?? 0
        let changed = s.nodes.values.filter { $0.gen > since && (isWorkingSet ? s.inWorkingSet($0) : $0.parent == container) }
        if !changed.isEmpty { observer.didUpdate(changed.map { Item($0) }) }
        let gone = s.tombstones.filter { $0.value > since }.map { NSFileProviderItemIdentifier($0.key) }
        if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone) }
        let names = changed.map(\.name).joined(separator: ", ")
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

/// Answers a string search over the whole fake cloud, `Beyond/` included, by case-insensitive substring.
final class SearchEnumerator: NSObject, NSFileProviderSearchEnumerator {
    let request: NSFileProviderStringSearchRequest
    let disk: Disk
    let started = Date()
    init(_ request: NSFileProviderStringSearchRequest, _ disk: Disk) { self.request = request; self.disk = disk }

    func invalidate() {
        log.notice("[\(self.disk.domain, privacy: .public)] search \"\(self.request.query, privacy: .public)\" invalidate after \(Int(Date().timeIntervalSince(self.started) * 1000)) ms")
    }

    func enumerateSearchResults(for observer: NSFileProviderSearchEnumerationObserver, startingAt startPage: NSFileProviderPage?) {
        let s = disk.read()
        let q = request.query.lowercased()
        let matches = s.nodes.values.filter { $0.name.lowercased().contains(q) }.sorted { $0.name < $1.name }
        let from = offset(startPage)
        let batch = Array(matches.dropFirst(from).prefix(min(observer.maximumNumberOfResultsPerPage, 100)))
        let names = batch.prefix(10).map { s.path(of: $0.id) }.joined(separator: ", ")
        log.notice("[\(self.disk.domain, privacy: .public)] search \"\(self.request.query, privacy: .public)\" desired \(self.request.desiredNumberOfResults) maxPerPage \(observer.maximumNumberOfResultsPerPage) from \(from): \(batch.count) of \(matches.count) [\(names, privacy: .public)]")
        observer.didEnumerate(batch.map { Result($0) })
        observer.finishEnumerating(upTo: from + batch.count < matches.count ? page(from + batch.count) : nil)
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension, NSFileProviderSearching {
    let domain: NSFileProviderDomain
    let disk: Disk
    var id: String { disk.domain }

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        self.disk = Disk(domain: domain.identifier.rawValue)
        super.init()
        log.notice("[\(self.id, privacy: .public)] init pid \(getpid()) userEnabled \(domain.userEnabled) supportsStringSearchRequest \(domain.supportsStringSearchRequest)")
    }
    func invalidate() { log.notice("[\(self.id, privacy: .public)] invalidate") }

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    func searchEnumerator(for request: NSFileProviderStringSearchRequest) -> any NSFileProviderSearchEnumerator {
        log.notice("[\(self.id, privacy: .public)] searchEnumerator \"\(request.query, privacy: .public)\" desired \(request.desiredNumberOfResults)")
        return SearchEnumerator(request, disk)
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = disk.read()
        if let item = makeItem(identifier.rawValue, s, domain: id) {
            if s.nodes[identifier.rawValue] != nil {
                log.notice("[\(self.id, privacy: .public)] item(for:) \(s.path(of: identifier.rawValue), privacy: .public) viewer \(request.isFileViewerRequest) system \(request.isSystemRequest)")
            }
            completionHandler(item, nil)
        } else {
            log.notice("[\(self.id, privacy: .public)] item(for:) \(identifier.rawValue, privacy: .public) → noSuchItem")
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = disk.read()
        let name = s.nodes[itemIdentifier.rawValue].map { s.path(of: $0.id) } ?? itemIdentifier.rawValue
        log.notice("[\(self.id, privacy: .public)] fetchContents \(name, privacy: .public) viewer \(request.isFileViewerRequest) system \(request.isSystemRequest)")
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, let manager else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        do {
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: disk.blob(n.id), to: url)
            completionHandler(url, Item(n), nil)
        } catch {
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    // Changes from Finder are logged and accepted as metadata only; the run makes its changes on the cloud side.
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
