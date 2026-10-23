// PROTOTYPE, throwaway. A replicated File Provider over the fake clouds in Model.swift. It logs every call
// the system makes, refuses changes with serverUnreachable while `refuse` is on, and keeps uploads open
// while `hold` is on, so the switch in System Settings can go off with changes waiting and in flight.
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
    let disk: Disk
    init(_ container: NSFileProviderItemIdentifier, _ disk: Disk) { self.container = container.rawValue; self.disk = disk }
    var isWorkingSet: Bool { container == NSFileProviderItemIdentifier.workingSet.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let s = disk.read()
        let nodes = isWorkingSet ? Array(s.nodes.values) : s.children(of: container)
        log.notice("[\(self.disk.domain, privacy: .public)] enumerateItems \(self.label, privacy: .public): \(nodes.count) items")
        observer.didEnumerate(nodes.map { Item($0) })
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let s = disk.read()
        let since = Int(String(decoding: syncAnchor.rawValue, as: UTF8.self)) ?? 0
        let changed = s.nodes.values.filter { $0.gen > since && (isWorkingSet || $0.parent == container) }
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
        let s = disk.read()
        return s.nodes[container].map { s.path(of: $0.id) } ?? container
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain
    let disk: Disk
    var id: String { disk.domain }

    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        self.disk = Disk(domain: domain.identifier.rawValue)
        super.init()
        log.notice("[\(self.id, privacy: .public)] init pid \(getpid()) userEnabled \(domain.userEnabled) disconnected \(domain.isDisconnected)")
    }
    deinit { log.notice("[\(self.id, privacy: .public)] deinit") }
    func invalidate() { log.notice("[\(self.id, privacy: .public)] invalidate") }

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    private func refused(_ call: String) -> Bool {
        guard disk.read().refuse else { return false }
        log.notice("[\(self.id, privacy: .public)] \(call, privacy: .public) → serverUnreachable (-1004)")
        return true
    }

    /// Runs `commit` once `hold` is off, like Kumo keeping a call open until MEGA has the upload (ADR-0012).
    /// Logs whether the system cancelled the call while it was held.
    private func afterHold(_ call: String, _ progress: Progress, cancelled: @escaping () -> Void, commit: @escaping () -> Void) {
        guard disk.read().hold else { commit(); return }
        log.notice("[\(self.id, privacy: .public)] \(call, privacy: .public) held")
        progress.cancellationHandler = { [id] in log.notice("[\(id, privacy: .public)] \(call, privacy: .public) progress cancelled by the system") }
        let start = Date()
        DispatchQueue.global().async { [disk, id] in
            while disk.read().hold && !progress.isCancelled { Thread.sleep(forTimeInterval: 0.5) }
            let secs = Int(Date().timeIntervalSince(start))
            log.notice("[\(id, privacy: .public)] \(call, privacy: .public) released after \(secs) s, cancelled \(progress.isCancelled)")
            progress.isCancelled ? cancelled() : commit()
        }
    }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        if let item = makeItem(identifier.rawValue, disk.read()) {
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
        log.notice("[\(self.id, privacy: .public)] fetchContents \(name, privacy: .public)")
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, let manager else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        do {
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: disk.blob(n.id), to: url)
            completionHandler(url, Item(n), nil)
        } catch {
            log.error("[\(self.id, privacy: .public)] fetchContents \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let isFolder = itemTemplate.contentType?.conforms(to: .folder) ?? false
        let pid = itemTemplate.parentItemIdentifier.rawValue
        let call = "createItem \(itemTemplate.filename)"
        log.notice("[\(self.id, privacy: .public)] \(call, privacy: .public) parent \(pid, privacy: .public) folder \(isFolder) contents \"\(firstLine(url), privacy: .public)\"")
        if refused(call) {
            completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable)); return Progress()
        }
        let progress = Progress(totalUnitCount: 1)
        let filename = itemTemplate.filename
        afterHold(call, progress, cancelled: { completionHandler(nil, [], false, CocoaError(.userCancelled)) }) { [disk, id] in
            let item = disk.update { s -> Item in
                s.gen += 1
                let nid = String(UUID().uuidString.prefix(8)).lowercased()
                s.nodes[nid] = Node(id: nid, parent: pid, name: filename, folder: isFolder, gen: s.gen)
                if let url, !isFolder { disk.write(nid, from: url, in: &s) }
                return Item(s.nodes[nid]!)
            }
            log.notice("[\(id, privacy: .public)] \(call, privacy: .public) → created \(item.node.id, privacy: .public)")
            progress.completedUnitCount = 1
            completionHandler(item, [], false, nil)
        }
        return progress
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let nid = item.itemIdentifier.rawValue
        let call = "modifyItem \(item.filename)"
        let base = String(decoding: version.contentVersion, as: UTF8.self)
        log.notice("[\(self.id, privacy: .public)] \(call, privacy: .public) fields \(changedFields.rawValue) base \(base, privacy: .public) contents \"\(firstLine(newContents), privacy: .public)\"")
        let changesContent = changedFields.contains(.contents)
        // Only uploads wait; last-used dates and the like are accepted so they don't add errors of their own.
        if changesContent, refused(call) {
            completionHandler(nil, [], false, NSFileProviderError(.serverUnreachable)); return Progress()
        }
        let progress = Progress(totalUnitCount: 1)
        let (filename, parent) = (item.filename, item.parentItemIdentifier.rawValue)
        let commit = { [disk, id] in
            let result = disk.update { s -> Item? in
                guard s.nodes[nid] != nil else { return nil }
                if changedFields.contains(.filename) { s.nodes[nid]?.name = filename }
                if changedFields.contains(.parentItemIdentifier) { s.nodes[nid]?.parent = parent }
                if changesContent, let newContents { disk.write(nid, from: newContents, in: &s) } else { s.touch(nid) }
                return s.nodes[nid].map { Item($0) }
            }
            if changesContent { log.notice("[\(id, privacy: .public)] \(call, privacy: .public) → uploaded") }
            progress.completedUnitCount = 1
            completionHandler(result, [], false, result == nil ? NSFileProviderError(.noSuchItem) : nil)
        }
        if changesContent {
            afterHold(call, progress, cancelled: { completionHandler(nil, [], false, CocoaError(.userCancelled)) }, commit: commit)
        } else {
            commit()
        }
        return progress
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let nid = identifier.rawValue
        log.notice("[\(self.id, privacy: .public)] deleteItem \(nid, privacy: .public)")
        if refused("deleteItem \(nid)") {
            completionHandler(NSFileProviderError(.serverUnreachable)); return Progress()
        }
        disk.update { $0.remove(nid, disk: disk) }
        completionHandler(nil)
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier, disk)
    }
}
