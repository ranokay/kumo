// PROTOTYPE, throwaway. A read-only replicated File Provider that serves the same tiny tree in every
// domain, so Finder has a root, a subfolder and a file to label. Nothing is stored.
import FileProvider
import UniformTypeIdentifiers
import os

let log = Logger(subsystem: "dev.ranokay.kumoproto.labels", category: "ext")
let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
let rootID = NSFileProviderItemIdentifier.rootContainer.rawValue
let trashID = NSFileProviderItemIdentifier.trashContainer.rawValue

struct Node {
    let id: String
    let parent: String
    let name: String
    let folder: Bool
}

/// Root holds `Folder/inside.txt` and `readme.txt`. The domain's identifier goes into file contents only.
let tree: [String: Node] = [
    rootID: Node(id: rootID, parent: rootID, name: "Root", folder: true),
    trashID: Node(id: trashID, parent: rootID, name: "Trash", folder: true),
    "folder": Node(id: "folder", parent: rootID, name: "Folder", folder: true),
    "readme": Node(id: "readme", parent: rootID, name: "readme.txt", folder: false),
    "inside": Node(id: "inside", parent: "folder", name: "inside.txt", folder: false),
]

final class Item: NSObject, NSFileProviderItem {
    let node: Node
    init(_ node: Node) { self.node = node }

    var itemIdentifier: NSFileProviderItemIdentifier { .init(node.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { .init(node.parent) }
    var filename: String { node.name }
    var contentType: UTType { node.folder ? .folder : .plainText }
    var documentSize: NSNumber? { node.folder ? nil : 64 }
    var creationDate: Date? { fixedDate }
    var contentModificationDate: Date? { fixedDate }
    var itemVersion: NSFileProviderItemVersion { NSFileProviderItemVersion(contentVersion: Data("1".utf8), metadataVersion: Data("1".utf8)) }
    var capabilities: NSFileProviderItemCapabilities { node.folder ? [.allowsReading, .allowsContentEnumerating] : [.allowsReading] }
}

let anchor = NSFileProviderSyncAnchor(Data("1".utf8))

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: String
    init(_ container: NSFileProviderItemIdentifier) { self.container = container.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let items: [Node]
        if container == NSFileProviderItemIdentifier.workingSet.rawValue {
            items = tree.values.filter { $0.id != rootID && $0.id != trashID }
        } else {
            items = tree.values.filter { $0.parent == container && $0.id != container && $0.id != trashID }
        }
        log.notice("enumerateItems \(self.container, privacy: .public): \(items.count) items")
        observer.didEnumerate(items.map { Item($0) })
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(anchor)
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain
    required init(domain: NSFileProviderDomain) {
        self.domain = domain
        super.init()
        log.notice("init domain \(domain.identifier.rawValue, privacy: .public) \"\(domain.displayName, privacy: .public)\" userEnabled \(domain.userEnabled)")
    }
    func invalidate() { log.notice("invalidate \(self.domain.identifier.rawValue, privacy: .public)") }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        if let node = tree[identifier.rawValue] {
            completionHandler(Item(node), nil)
        } else {
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        guard let node = tree[itemIdentifier.rawValue], !node.folder, let manager = NSFileProviderManager(for: domain) else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        do {
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            try Data("\(node.name) in domain \(domain.identifier.rawValue)\n".utf8).write(to: url)
            completionHandler(url, Item(node), nil)
        } catch {
            completionHandler(nil, nil, error)
        }
        return Progress()
    }

    /// The tree is read-only; anything the system tries to create (such as `.DS_Store`) stays on the Mac.
    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        log.notice("createItem \(itemTemplate.filename, privacy: .public) → excludedFromSync")
        completionHandler(nil, [], false, NSFileProviderError(.excludedFromSync))
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        // Last-used dates and the like: answer with the unchanged item.
        completionHandler(tree[item.itemIdentifier.rawValue].map { Item($0) }, [], false, nil)
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(NSFileProviderError(.deletionRejected))
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier)
    }
}
