// PROTOTYPE, throwaway. A replicated File Provider over the fake tree in Model.swift. It logs every
// call the system makes, and in mode (a) refuses content and change calls with notAuthenticated.
import FileProvider
import UniformTypeIdentifiers
import os

let log = Logger(subsystem: appBundleID, category: "ext")
let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

final class Item: NSObject, NSFileProviderItem {
    let node: Node
    init(_ node: Node) { self.node = node }

    static let root = Node(id: rootID, parent: rootID, name: "Kumo", folder: true, gen: 1)
    static let trash = Node(id: trashID, parent: rootID, name: "Trash", folder: true, gen: 1)

    var itemIdentifier: NSFileProviderItemIdentifier { .init(node.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .init(node.parent) }
    var filename: String { node.name }
    var contentType: UTType {
        node.folder ? .folder : UTType(filenameExtension: (node.name as NSString).pathExtension) ?? .data
    }
    var documentSize: NSNumber? { node.folder ? nil : NSNumber(value: node.size) }
    var creationDate: Date? { fixedDate }
    var contentModificationDate: Date? { fixedDate.addingTimeInterval(Double(node.contentGen)) }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("\(node.contentGen)".utf8), metadataVersion: Data("\(node.gen)".utf8))
    }
    var capabilities: NSFileProviderItemCapabilities {
        var c: NSFileProviderItemCapabilities = [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting]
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

/// The first line of a file, so the log shows which edit reached the extension.
func firstLine(_ url: URL?) -> String {
    guard let url, let data = try? Data(contentsOf: url) else { return "-" }
    return String(decoding: data.prefix(80), as: UTF8.self).replacingOccurrences(of: "\n", with: "⏎")
}

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: String
    init(_ container: NSFileProviderItemIdentifier) { self.container = container.rawValue }
    var isWorkingSet: Bool { container == NSFileProviderItemIdentifier.workingSet.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let s = Disk.read()
        let nodes = isWorkingSet ? Array(s.nodes.values) : s.children(of: container)
        log.notice("enumerateItems \(self.label, privacy: .public): \(nodes.count) items, authFail \(s.authFail)")
        observer.didEnumerate(nodes.map { Item($0) })
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let s = Disk.read()
        let since = Int(String(decoding: syncAnchor.rawValue, as: UTF8.self)) ?? 0
        let changed = s.nodes.values.filter { $0.gen > since && (isWorkingSet || $0.parent == container) }
        if !changed.isEmpty { observer.didUpdate(changed.map { Item($0) }) }
        let gone = s.tombstones.filter { $0.value > since }.map { NSFileProviderItemIdentifier($0.key) }
        if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone) }
        let names = changed.map(\.name).joined(separator: ", ")
        log.notice("enumerateChanges \(self.label, privacy: .public) since \(since): updated [\(names, privacy: .public)], deleted \(gone.count)")
        observer.finishEnumeratingChanges(upTo: anchor(s.gen), moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(anchor(Disk.read().gen))
    }

    private var label: String {
        if isWorkingSet { return "workingSet" }
        if container == rootID { return "root" }
        let s = Disk.read()
        return s.nodes[container].map { s.path(of: $0.id) } ?? container
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain
    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        log.notice("init domain \(domain.identifier.rawValue, privacy: .public) disconnected \(domain.isDisconnected) userEnabled \(domain.userEnabled)")
    }
    func invalidate() { log.notice("invalidate") }

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    /// Mode (a): the Account is signed out.
    private func refused(_ call: String) -> Bool {
        guard Disk.read().authFail else { return false }
        log.notice("\(call, privacy: .public) → notAuthenticated (-1000)")
        return true
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = Disk.read()
        if let item = makeItem(identifier.rawValue, s) {
            log.notice("item(for:) \(identifier.rawValue, privacy: .public) \(item.filename, privacy: .public)")
            completionHandler(item, nil)
        } else {
            log.notice("item(for:) \(identifier.rawValue, privacy: .public) → noSuchItem")
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = Disk.read()
        let name = s.nodes[itemIdentifier.rawValue].map { s.path(of: $0.id) } ?? itemIdentifier.rawValue
        log.notice("fetchContents \(name, privacy: .public) id \(itemIdentifier.rawValue, privacy: .public)")
        if refused("fetchContents \(name)") {
            completionHandler(nil, nil, NSFileProviderError(.notAuthenticated)); return Progress()
        }
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, let manager else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        do {
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: Disk.blob(n.id), to: url)
            completionHandler(url, Item(n), nil)
        } catch {
            log.error("fetchContents \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let isFolder = itemTemplate.contentType?.conforms(to: .folder) ?? false
        let tid = itemTemplate.itemIdentifier.rawValue
        let pid = itemTemplate.parentItemIdentifier.rawValue
        let line = firstLine(url)
        log.notice("""
            createItem \(itemTemplate.filename, privacy: .public) template \(tid, privacy: .public) parent \(pid, privacy: .public) \
            folder \(isFolder) fields \(fields.rawValue) options \(options.rawValue) contents "\(line, privacy: .public)"
            """)
        if refused("createItem \(itemTemplate.filename)") {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated)); return Progress()
        }
        let item = Disk.update { s -> Item in
            s.gen += 1
            let id = String(UUID().uuidString.prefix(8)).lowercased()
            var n = Node(id: id, parent: pid, name: itemTemplate.filename, folder: isFolder, gen: s.gen)
            if let url, !isFolder, (try? FileManager.default.copyItem(at: url, to: Disk.blob(id))) != nil {
                n.size = (try? FileManager.default.attributesOfItem(atPath: Disk.blob(id).path)[.size] as? Int) ?? 0
            }
            s.nodes[id] = n
            return Item(n)
        }
        log.notice("createItem \(itemTemplate.filename, privacy: .public) → created id \(item.node.id, privacy: .public)")
        completionHandler(item, [], false, nil)
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let id = item.itemIdentifier.rawValue
        let line = firstLine(newContents)
        log.notice("""
            modifyItem \(item.filename, privacy: .public) id \(id, privacy: .public) fields \(changedFields.rawValue) \
            options \(options.rawValue) base \(String(decoding: version.contentVersion, as: UTF8.self), privacy: .public) \
            contents "\(line, privacy: .public)"
            """)
        if refused("modifyItem \(item.filename)") {
            completionHandler(nil, [], false, NSFileProviderError(.notAuthenticated)); return Progress()
        }
        let result = Disk.update { s -> Item? in
            guard var n = s.nodes[id] else { return nil }
            if changedFields.contains(.filename) { n.name = item.filename }
            if changedFields.contains(.parentItemIdentifier) { n.parent = item.parentItemIdentifier.rawValue }
            if changedFields.contains(.contents), let newContents {
                try? FileManager.default.removeItem(at: Disk.blob(id))
                try? FileManager.default.copyItem(at: newContents, to: Disk.blob(id))
                n.size = (try? FileManager.default.attributesOfItem(atPath: Disk.blob(id).path)[.size] as? Int) ?? 0
                n.contentGen += 1
            }
            s.nodes[id] = n
            s.touch(id)
            return s.nodes[id].map { Item($0) }
        }
        completionHandler(result, [], false, result == nil ? NSFileProviderError(.noSuchItem) : nil)
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let id = identifier.rawValue
        log.notice("deleteItem id \(id, privacy: .public) options \(options.rawValue)")
        if refused("deleteItem \(id)") {
            completionHandler(NSFileProviderError(.notAuthenticated)); return Progress()
        }
        Disk.update { $0.remove(id) }
        completionHandler(nil)
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        log.notice("enumerator(for:) \(containerItemIdentifier.rawValue, privacy: .public)")
        return Enumerator(containerItemIdentifier)
    }
}
