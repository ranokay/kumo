// PROTOTYPE, throwaway. A replicated File Provider over the fake tree in Model.swift that
// shows each variant's badges and Finder actions. No MEGA, no tests, minimal error handling.
import AppKit
import FileProvider
import UniformTypeIdentifiers
import os

let log = Logger(subsystem: appBundleID, category: "ext")
let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)

final class Item: NSObject, NSFileProviderItem, NSFileProviderItemDecorating {
    let node: Node
    let ctx: Context
    init(_ node: Node, _ ctx: Context) { self.node = node; self.ctx = ctx }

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
    var contentModificationDate: Date? { fixedDate }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data("\(node.contentGen)".utf8), metadataVersion: Data("\(node.gen)".utf8))
    }
    var contentPolicy: NSFileProviderContentPolicy {
        node.marked && !ctx.inTrash ? .downloadEagerlyAndKeepDownloaded : .inherited
    }

    // Access levels as decided in ADR-0006: read/write is add-only, Shared folder tops stay in place.
    var capabilities: NSFileProviderItemCapabilities {
        var read: NSFileProviderItemCapabilities = [.allowsReading]
        if node.folder { read.insert(.allowsContentEnumerating) }
        if node.id == rootID || node.variant != nil { return read.union(.allowsAddingSubItems) }
        // A read-only trash container left Finder's Move to Trash hanging; the trash must accept items.
        if node.id == trashID { return read.union([.allowsAddingSubItems, .allowsWriting]) }
        if node.sharedWithMe { return read }
        switch ctx.shareRoot?.access {
        case "r": return read
        case "rw": return node.folder ? read.union(.allowsAddingSubItems) : read
        default:
            var all = read.union([.allowsWriting, .allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting])
            if node.access != nil { all.subtract([.allowsRenaming, .allowsReparenting, .allowsTrashing, .allowsDeleting]) }
            return all
        }
    }

    var fileSystemFlags: NSFileProviderFileSystemFlags {
        var f: NSFileProviderFileSystemFlags = [.userReadable]
        if node.folder { f.insert(.userExecutable) }
        if capabilities.contains(.allowsWriting) { f.insert(.userWritable) }
        return f
    }

    var isShared: Bool { ctx.shareRoot != nil }
    var isSharedByCurrentUser: Bool { ctx.shareRoot?.outgoing == true }
    var ownerNameComponents: PersonNameComponents? { person(ctx.shareRoot?.owner) }
    var mostRecentEditorNameComponents: PersonNameComponents? { person(node.addedBy) }

    private func person(_ name: String?) -> PersonNameComponents? {
        guard let name else { return nil }
        var p = PersonNameComponents()
        p.givenName = name
        return p
    }

    /// Read by the action rules and alert rules in Spec.swift.
    var userInfo: [AnyHashable: Any]? {
        guard let v = ctx.variant, !ctx.inTrash else { return [:] }
        var u: [String: Any] = ["v": v]
        if node.marked { u["kdm"] = true; u["kd.inherited"] = true }
        if node.link { u["lk"] = true }
        let incoming = ctx.shareRoot?.access != nil
        let fixed = node.variant != nil || node.sharedWithMe || node.recovered
        if !fixed, !incoming || ctx.shareRoot?.access == "full" { u["cl"] = true }
        if node.folder, !fixed, !incoming, !ctx.inSharedWithMe { u["cs"] = true }
        if node.versions > 1 { u["hv"] = true }
        if let r = ctx.shareRoot {
            u["sr"] = r.id
            u["srn"] = r.name
            if r.id == node.id { u["srt"] = true }
            if let o = r.owner {
                u["own"] = o
                u["accl"] = ["r": "Read-only", "rw": "Read/write", "full": "Full access"][r.access ?? ""] ?? ""
            } else {
                u["out"] = true
            }
        }
        if let a = node.addedBy { u["addby"] = a }
        if v == "B", cornerStatesOfNode.count > 1 { u["bl"] = cornerStatesOfNode.map { cornerLabels[$0]! }.joined(separator: ", ") }
        if node.folder { u["q"] = "12.4 GB" }
        return u
    }

    /// Variant B's corner badge states this item has, in priority order.
    var cornerStatesOfNode: [String] {
        let access = ["r": "readonly", "rw": "addonly", "full": "full"][node.access ?? ""]
        let has = ["kept": node.marked, "conflict": node.conflicted, "link": node.link]
        return cornerStates.filter { has[$0] == true || $0 == access }
    }

    var decorations: [NSFileProviderItemDecorationIdentifier]? {
        guard let v = ctx.variant, !ctx.inTrash else { return nil }
        var d: [Deco] = []
        switch v {
        case "A":
            if node.marked { d.append(.aKept) }
        case "B":
            // Finder drew the second of two corner badges, against the header's "first", so return one at most.
            let states = cornerStatesOfNode
            var ids: [String] = []
            if states.count == 1 { ids.append(Deco(rawValue: "b." + states[0])!.id) }
            if states.count > 1 { ids.append(StackArt(front: art(states[0]), back: art(states[1])).decorationID) }
            if node.recovered { ids.append(Deco.bRecovered.id) }
            return ids.map { NSFileProviderItemDecorationIdentifier($0) }
        default:
            if node.marked { d.append(.cKept) }
            if node.conflicted { d.append(.cConflict) }
            if node.access != nil {
                d.append(.cShare)
            } else if node.addedBy != nil, ctx.shareRoot?.owner != nil {
                d.append(.cAddedBy)
            }
            if node.outgoing { d.append(.cSharedByYou) }
            if node.link { d.append(.cLink) }
            if node.recovered { d.append(.cRecovered) }
            d.append(.cStatus)
        }
        return d.map { NSFileProviderItemDecorationIdentifier($0.id) }
    }
}

func makeItem(_ id: String, _ s: Store) -> Item? {
    switch id {
    case rootID: return Item(Item.root, Context())
    case trashID: return Item(Item.trash, Context())
    default: return s.nodes[id].map { Item($0, s.context(of: $0.id)) }
    }
}

func anchor(_ gen: Int) -> NSFileProviderSyncAnchor { NSFileProviderSyncAnchor(Data("\(gen)".utf8)) }

final class Enumerator: NSObject, NSFileProviderEnumerator {
    let container: String
    init(_ container: NSFileProviderItemIdentifier) { self.container = container.rawValue }
    var isWorkingSet: Bool { container == NSFileProviderItemIdentifier.workingSet.rawValue }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let s = Disk.read()
        let nodes = (isWorkingSet ? Array(s.nodes.values) : s.children(of: container)).filter { !s.isHidden($0.id) }
        log.info("enumerateItems \(self.container, privacy: .public): \(nodes.count) items")
        observer.didEnumerate(nodes.map { Item($0, s.context(of: $0.id)) })
        observer.finishEnumerating(upTo: nil)
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from syncAnchor: NSFileProviderSyncAnchor) {
        let s = Disk.read()
        let since = Int(String(decoding: syncAnchor.rawValue, as: UTF8.self)) ?? 0
        let changed = s.nodes.values.filter { $0.gen > since && (isWorkingSet || $0.parent == container) && !s.isHidden($0.id) }
        if !changed.isEmpty { observer.didUpdate(changed.map { Item($0, s.context(of: $0.id)) }) }
        let goneIDs = s.tombstones.filter { $0.value > since }.map(\.key)
        let gone = goneIDs.map { NSFileProviderItemIdentifier($0) }
        if !gone.isEmpty { observer.didDeleteItems(withIdentifiers: gone) }
        let names = changed.map(\.name).joined(separator: ", ")
        log.info("changes \(self.container, privacy: .public) since \(since): updated [\(names, privacy: .public)], deleted \(goneIDs, privacy: .public)")
        observer.finishEnumeratingChanges(upTo: anchor(s.gen), moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(anchor(Disk.read().gen))
    }
}

final class Ext: NSObject, NSFileProviderReplicatedExtension, NSFileProviderCustomAction {
    let domain: NSFileProviderDomain
    required init(domain: NSFileProviderDomain) { self.domain = domain; super.init() }
    func invalidate() {}

    var manager: NSFileProviderManager? { NSFileProviderManager(for: domain) }

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = Disk.read()
        if !s.isHidden(identifier.rawValue), let item = makeItem(identifier.rawValue, s) {
            completionHandler(item, nil)
        } else {
            log.info("item \(identifier.rawValue, privacy: .public) → noSuchItem")
            completionHandler(nil, NSFileProviderError(.noSuchItem))
        }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest,
                       completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        let s = Disk.read()
        guard let n = s.nodes[itemIdentifier.rawValue], !n.folder, let manager else {
            completionHandler(nil, nil, NSFileProviderError(.noSuchItem)); return Progress()
        }
        do {
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(UUID().uuidString)
            try FileManager.default.copyItem(at: Disk.blob(n.id), to: url)
            log.info("fetchContents \(n.name, privacy: .public) id \(n.id, privacy: .public)")
            completionHandler(url, Item(n, s.context(of: n.id)), nil)
        } catch {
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
        log.info("""
            createItem \(itemTemplate.filename, privacy: .public) template id \(tid, privacy: .public) parent \(pid, privacy: .public) \
            folder \(isFolder) fields \(fields.rawValue) options \(options.rawValue) contents \(url != nil) \
            version \(itemTemplate.itemVersion.map { String(decoding: $0.contentVersion, as: UTF8.self) } ?? "nil", privacy: .public)
            """)
        let s0 = Disk.read()
        if s0.rulesOn, matchesRule(itemTemplate.filename, folder: isFolder) {
            log.info("createItem \(itemTemplate.filename, privacy: .public) → excludedFromSync (rule)")
            completionHandler(nil, [], false, NSFileProviderError(.excludedFromSync))
            return Progress()
        }
        if options.contains(.deletionConflicted), s0.isHidden(tid) {
            log.info("createItem \(itemTemplate.filename, privacy: .public) → excludedFromSync (deletion conflict on a hidden item)")
            completionHandler(nil, [], false, NSFileProviderError(.excludedFromSync))
            return Progress()
        }
        let item = Disk.update { s -> Item in
            s.gen += 1
            let id = String(UUID().uuidString.prefix(8)).lowercased()
            var n = Node(id: id, parent: itemTemplate.parentItemIdentifier.rawValue, name: itemTemplate.filename, folder: isFolder, gen: s.gen)
            if let url, !isFolder, (try? FileManager.default.copyItem(at: url, to: Disk.blob(id))) != nil {
                n.size = (try? FileManager.default.attributesOfItem(atPath: Disk.blob(id).path)[.size] as? Int) ?? 0
            }
            s.nodes[id] = n
            return Item(n, s.context(of: id))
        }
        log.info("createItem \(itemTemplate.filename, privacy: .public) → created id \(item.node.id, privacy: .public)")
        completionHandler(item, [], false, nil)
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        let id = item.itemIdentifier.rawValue
        let isFolder = item.contentType?.conforms(to: .folder) ?? false
        log.info("""
            modifyItem \(item.filename, privacy: .public) id \(id, privacy: .public) fields \(changedFields.rawValue) \
            options \(options.rawValue) contents \(newContents != nil) \
            base \(String(decoding: version.contentVersion, as: UTF8.self), privacy: .public)
            """)
        let s0 = Disk.read()
        let refusal: (String, NSFileProviderError.Code)? =
            if s0.isExcludedLate(id) { ("late exclusion", .excludedFromSync) }
            else if s0.rulesOn, changedFields.contains(.filename), matchesRule(item.filename, folder: isFolder) { ("rule", .excludedFromSync) }
            else if s0.nodes[id]?.blockUpload == true, changedFields.contains(.contents) { ("upload blocked", .cannotSynchronize) }
            else { nil }
        if let (why, code) = refusal {
            log.info("modifyItem \(item.filename, privacy: .public) → error \(code.rawValue) (\(why, privacy: .public))")
            completionHandler(nil, [], false, NSFileProviderError(code))
            return Progress()
        }
        let result = Disk.update { s -> Item? in
            guard var n = s.nodes[id] else { return nil }
            if changedFields.contains(.filename) { n.name = item.filename }
            let moved = changedFields.contains(.parentItemIdentifier) && n.parent != item.parentItemIdentifier.rawValue
            if moved { n.parent = item.parentItemIdentifier.rawValue }
            if changedFields.contains(.contents), let newContents {
                try? FileManager.default.removeItem(at: Disk.blob(id))
                try? FileManager.default.copyItem(at: newContents, to: Disk.blob(id))
                n.size = (try? FileManager.default.attributesOfItem(atPath: Disk.blob(id).path)[.size] as? Int) ?? 0
                n.contentGen += 1
            }
            s.nodes[id] = n
            s.touch(id)
            // Descendants inherit share state from their folders, so republish them after a move.
            if moved { for d in s.descendants(of: id) { s.touch(d.id) } }
            log.info("modifyItem \(n.name, privacy: .public) fields \(changedFields.rawValue)")
            return s.nodes[id].map { Item($0, s.context(of: id)) }
        }
        completionHandler(result, [], false, result == nil ? NSFileProviderError(.noSuchItem) : nil)
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        let id = identifier.rawValue
        let outcome = Disk.update { s -> String in
            guard let n = s.nodes[id] else { return "unknown id" }
            // After a late exclusion the cloud copy stays; the prototype only stops enumerating it.
            if s.isExcludedLate(id) || s.isHidden(id) {
                s.nodes[id]?.hidden = true
                return "\(n.name): forgotten, cloud copy kept"
            }
            s.remove(id)
            return "\(n.name): removed"
        }
        log.info("""
            deleteItem id \(id, privacy: .public) options \(options.rawValue) \
            base \(String(decoding: version.contentVersion, as: UTF8.self), privacy: .public) → \(outcome, privacy: .public)
            """)
        completionHandler(nil)
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        Enumerator(containerItemIdentifier)
    }

    // MARK: Finder actions

    func performAction(identifier actionIdentifier: NSFileProviderExtensionActionIdentifier,
                       onItemsWithIdentifiers itemIdentifiers: [NSFileProviderItemIdentifier],
                       completionHandler: @escaping (Error?) -> Void) -> Progress {
        let key = actionIdentifier.rawValue.replacingOccurrences(of: extBundleID + ".", with: "")
        let verb = key.split(separator: ".").last.map(String.init) ?? key
        let ids = itemIdentifiers.map(\.rawValue)
        log.info("action \(key, privacy: .public) on \(ids.count) items")
        switch verb {
        case "keep":
            let files = Disk.update { s -> [String] in
                let offered = ids.filter { s.nodes[$0]?.marked == false && !s.context(of: $0).underMark }
                offered.forEach { s.mark($0) }
                return offered.flatMap { [$0] + s.descendants(of: $0).map(\.id) }.filter { s.nodes[$0]?.folder == false }
            }
            signal()
            download(files)
        case "stop":
            Disk.update { s in
                for id in ids where s.nodes[id]?.marked == true { s.nodes[id]?.marked = false; s.touch(id) }
            }
            signal()
        case "copylink", "getlink":
            let names = Disk.update { s -> [String] in
                ids.compactMap { id in
                    guard s.nodes[id] != nil else { return nil }
                    s.nodes[id]?.link = true
                    s.touch(id)
                    return s.nodes[id]?.name
                }
            }
            let links = ids.map { "https://mega.nz/file/PROTOTYPE-\($0)#not-a-real-key" }.joined(separator: "\n")
            // Open question from the API research: can the extension write the pasteboard itself?
            NSPasteboard.general.clearContents()
            let pasted = NSPasteboard.general.setString(links, forType: .string)
            log.info("extension pasteboard write: \(pasted)")
            let body = names.count == 1 ? "The link to “\(names[0])” is on the clipboard." : "Links to \(names.count) items are on the clipboard."
            launchApp(["link", links, "Link copied", body])
            signal()
        case "removelink":
            Disk.update { s in for id in ids where s.nodes[id]?.link == true { s.nodes[id]?.link = false; s.touch(id) } }
            signal()
        case "share":
            launchApp(["open", "https://mega.nz/fm/shares"])
        case "versions", "web":
            launchApp(["open", "https://mega.nz/fm"])
        default: // refresh
            signal()
        }
        completionHandler(nil)
        return Progress()
    }

    private func signal() {
        manager?.signalEnumerator(for: .workingSet) { error in
            if let error { log.error("signal failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    private func download(_ ids: [String]) {
        guard let manager else { return }
        Task {
            for id in ids {
                do { try await manager.requestDownloadForItem(withIdentifier: .init(id)) }
                catch { log.error("download \(id, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
            }
        }
    }

    /// Kumo's real extension hands UI work to the menu-bar app; the prototype launches its host app.
    private func launchApp(_ arguments: [String]) {
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = arguments
        config.activates = false
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: app, configuration: config) { _, error in
            if let error { log.error("launch app failed: \(error.localizedDescription, privacy: .public)") }
        }
    }
}
