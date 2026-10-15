import FileProvider
import UniformTypeIdentifiers
import os

let log = Logger(subsystem: "dev.ranokay.fpspike", category: "ext")
let payload = Data("hello from fpspike\n".utf8)
let fileID = NSFileProviderItemIdentifier("hello")

final class Item: NSObject, NSFileProviderItem {
    let itemIdentifier: NSFileProviderItemIdentifier
    let parentItemIdentifier: NSFileProviderItemIdentifier = .rootContainer
    let filename: String
    let contentType: UTType
    let documentSize: NSNumber?
    var capabilities: NSFileProviderItemCapabilities { [.allowsReading, .allowsContentEnumerating] }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("1".utf8), metadataVersion: Data("1".utf8))
    }
    init(_ id: NSFileProviderItemIdentifier, _ name: String, _ type: UTType, _ size: Int?) {
        itemIdentifier = id; filename = name; contentType = type; documentSize = size.map { NSNumber(value: $0) }
    }
    static let root = Item(.rootContainer, "root", .folder, nil)
    static let file = Item(fileID, "hello.txt", .plainText, payload.count)
}

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: NSFileProviderItemIdentifier
    init(_ c: NSFileProviderItemIdentifier) { container = c }
    func invalidate() {}
    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        log.info("enumerateItems \(self.container.rawValue, privacy: .public)")
        if container == .rootContainer { observer.didEnumerate([Item.file]) }
        observer.finishEnumerating(upTo: nil)
    }
    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: anchor, moreComing: false)
    }
    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(NSFileProviderSyncAnchor(Data("a".utf8)))
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension {
    let domain: NSFileProviderDomain
    required init(domain: NSFileProviderDomain) { self.domain = domain; super.init(); log.info("ext init") }
    func invalidate() {}
    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        switch identifier {
        case .rootContainer: completionHandler(Item.root, nil)
        case fileID: completionHandler(Item.file, nil)
        default: completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }
    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        log.info("fetchContents \(itemIdentifier.rawValue, privacy: .public)")
        do {
            let dir = try NSFileProviderManager(for: domain)!.temporaryDirectoryURL()
            let url = dir.appendingPathComponent(UUID().uuidString)
            try payload.write(to: url)
            completionHandler(url, Item.file, nil)
        } catch {
            log.error("fetchContents failed: \(error.localizedDescription, privacy: .public)")
            completionHandler(nil, nil, error)
        }
        return Progress()
    }
    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, CocoaError(.featureUnsupported)); return Progress()
    }
    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        completionHandler(nil, [], false, CocoaError(.featureUnsupported)); return Progress()
    }
    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        completionHandler(CocoaError(.featureUnsupported)); return Progress()
    }
    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier)
    }
}
