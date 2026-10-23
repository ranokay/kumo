import CryptoKit
import Darwin
import Foundation
import MEGASdk
import MegaApiShim

let groupID = "2W2K6387KJ.group.dev.ranokay.kumo.megaspike"
let seedFolderName = "Kumo spike nodes"
let usage = """
    usage: MegaSpike login             (email and password on stdin, one per line)
           MegaSpike resume [--lru <nodes>] [--walk ...]   (each --walk visits the whole tree once)
           MegaSpike seed <folders> <files-per-folder>
           MegaSpike unseed
           MegaSpike tree              (Cloud Drive and Shared with me, with handles and versions)
           MegaSpike quota             (the Account's transfer figures)
           MegaSpike stream <path | handle> <offset>:<length> ... [--parallel] [--version <n>]
                            [--max-speed <bytes/s>] [--min-rate <bytes/s>] [--cancel-at <bytes>]
                            (offsets and lengths take K, M, G suffixes; a negative offset counts from the end)
           MegaSpike serve <path | handle> <seconds>   (prints the file's URL on the SDK's HTTP server and keeps it up)
           MegaSpike logout
    """

struct SpikeError: Error, CustomStringConvertible {
    let description: String
}

struct MegaError: Error, CustomStringConvertible {
    let code: Int
    let name: String
    var description: String { "\(name) (\(code))" }
}

/// Bridges request completions to async/await. The wrapper calls per-request
/// delegates on the main queue.
@MainActor
final class Requests: NSObject, MEGARequestDelegate {
    private var remaining = 0
    private var nodeHandle: UInt64 = 0
    private var failure: MegaError?
    private var continuation: CheckedContinuation<UInt64, Error>?
    /// Transfer used and maximum from the last account details request.
    private(set) var accountTransfer: (used: Int64, max: Int64)?

    /// Starts `count` requests through `start` and waits for all of them.
    /// Returns the node handle of the last one to finish.
    func run(_ count: Int = 1, _ start: (Int, Requests) -> Void) async throws -> UInt64 {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            remaining = count
            failure = nil
            for index in 0..<count { start(index, self) }
        }
    }

    nonisolated func onRequestFinish(_ api: MEGASdk, request: MEGARequest, error: MEGAError) {
        let failure = error.type == .apiOk ? nil : MegaError(code: error.type.rawValue, name: error.name)
        let handle = request.nodeHandle
        let transfer = request.megaAccountDetails.map { (used: $0.transferUsed, max: $0.transferMax) }
        MainActor.assumeIsolated {
            if let transfer { accountTransfer = transfer }
            finish(handle: handle, failure: failure)
        }
    }

    private func finish(handle: UInt64, failure: MegaError?) {
        nodeHandle = handle
        self.failure = self.failure ?? failure
        remaining -= 1
        guard remaining == 0, let continuation else { return }
        self.continuation = nil
        if let failure = self.failure {
            continuation.resume(throwing: failure)
        } else {
            continuation.resume(returning: nodeHandle)
        }
    }
}

/// Records when the SDK reports the Account as up to date with the server.
@MainActor
final class NodesCurrentWatcher: NSObject, MEGAGlobalDelegate {
    private(set) var reachedAt: ContinuousClock.Instant?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard reachedAt == nil else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    nonisolated func onEvent(_ api: MEGASdk, event: MEGAEvent) {
        if event.type == .streamOverquota || event.type == .transferQuotaState {
            print("event \(event.type == .streamOverquota ? "STREAM_OVERQUOTA" : "TRANSFER_QUOTA_STATE"): \(event.number)")
        }
        guard event.type == .nodesCurrent else { return }
        let now = ContinuousClock.now
        MainActor.assumeIsolated {
            reachedAt = reachedAt ?? now
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
    }
}

/// Records one `startStreaming` range. The wrapper calls `onTransferData` on the SDK's
/// thread, synchronously, and the other callbacks on the main queue.
final class StreamProbe: NSObject, MEGATransferDelegate, @unchecked Sendable {
    let offset: Int64
    let length: Int64
    let cancelAt: Int64?
    let started = ContinuousClock.now
    private let lock = NSLock()
    private var hasher = SHA256()
    private(set) var firstByte: ContinuousClock.Instant?
    private(set) var lastByte: ContinuousClock.Instant?
    private(set) var received: Int64 = 0
    private(set) var chunks: [Int] = []
    private(set) var outOfOrder = 0
    private(set) var peakFootprint = 0.0
    private(set) var temporaryErrors: [String] = []
    private(set) var finish: (error: String, state: Int)?
    private(set) var tag = 0
    private var continuation: CheckedContinuation<Void, Never>?

    init(offset: Int64, length: Int64, cancelAt: Int64?) {
        self.offset = offset
        self.length = length
        self.cancelAt = cancelAt
    }

    var digest: String {
        lock.withLock { hasher.finalize().prefix(6).map { String(format: "%02x", $0) }.joined() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let done = lock.withLock {
                if finish == nil { self.continuation = continuation }
                return finish != nil
            }
            if done { continuation.resume() }
        }
    }

    func onTransferStart(_ api: MEGASdk, transfer: MEGATransfer) {
        lock.withLock { tag = transfer.tag }
    }

    func onTransferData(_ api: MEGASdk, transfer: MEGATransfer, buffer: Data) -> Bool {
        let now = ContinuousClock.now
        let footprint = footprintMiB()
        return lock.withLock {
            firstByte = firstByte ?? now
            lastByte = now
            // transferredBytes already counts this buffer.
            if transfer.startPos + transfer.transferredBytes - Int64(buffer.count) != offset + received {
                outOfOrder += 1
            }
            received += Int64(buffer.count)
            chunks.append(buffer.count)
            hasher.update(data: buffer)
            peakFootprint = max(peakFootprint, footprint)
            return cancelAt.map { received < $0 } ?? true
        }
    }

    func onTransferTemporaryError(_ api: MEGASdk, transfer: MEGATransfer, error: MEGAError) {
        let elapsed = (ContinuousClock.now - started) / .milliseconds(1)
        lock.withLock { temporaryErrors.append("\(error.name) value \(error.value) at \(Int(elapsed)) ms") }
    }

    func onTransferFinish(_ api: MEGASdk, transfer: MEGATransfer, error: MEGAError) {
        let waiting = lock.withLock {
            finish = (error.name, transfer.state.rawValue)
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume()
    }
}

/// Parses `1536`, `64K`, `1M`, `-1M` (binary units).
func parseSize(_ text: Substring) -> Int64? {
    let units: [Character: Int64] = ["K": 1 << 10, "M": 1 << 20, "G": 1 << 30]
    guard let last = text.last else { return nil }
    if let unit = units[last] {
        return Int64(text.dropLast()).map { $0 * unit }
    }
    return Int64(text)
}

func formatSize(_ bytes: Int64) -> String {
    switch abs(bytes) {
    case 1 << 20 ..< Int64.max: return String(format: "%.1f MiB", Double(bytes) / 1_048_576)
    case 1 << 10 ..< 1 << 20: return String(format: "%.1f KiB", Double(bytes) / 1024)
    default: return "\(bytes) B"
    }
}

/// Prints one line per phase: time since launch, the process's physical
/// footprint (the figure jetsam and Activity Monitor use), and live malloc bytes.
@MainActor
struct Timeline {
    let start = ContinuousClock.now

    func mark(_ phase: String, at instant: ContinuousClock.Instant = .now, _ detail: String = "") {
        let ms = (instant - start) / .milliseconds(1)
        let columns = [
            phase.padding(toLength: 24, withPad: " ", startingAt: 0),
            String(format: "%8.0f ms", ms),
            String(format: "%8.1f MiB", footprintMiB()),
            String(format: "%8.1f MiB live", heapInUseMiB()),
            detail,
        ]
        print(columns.joined(separator: "  "))
    }
}

func footprintMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

/// Bytes malloc has handed out and not had back; the footprint also counts
/// freed pages malloc keeps.
func heapInUseMiB() -> Double {
    var stats = malloc_statistics_t()
    malloc_zone_statistics(nil, &stats)
    return Double(stats.size_in_use) / 1_048_576
}

@MainActor
struct Spike {
    let sdk: MEGASdk
    let requests = Requests()
    let watcher = NodesCurrentWatcher()
    let timeline = Timeline()
    let sessionFile: URL

    init() throws {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw SpikeError(description: "no app-group container for \(groupID)")
        }
        let cache = group.appending(path: "megaspike/cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        sessionFile = group.appending(path: "megaspike/session")

        timeline.mark("start", ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"].map { "sandbox: \($0)" } ?? "not sandboxed")
        // MEGASPIKE_LOG=debug or =max for the SDK's direct read logs; any other value gives info.
        let logLevel: MEGALogLevel = switch ProcessInfo.processInfo.environment["MEGASPIKE_LOG"] {
        case nil: .fatal
        case "debug": .debug
        case "max": .max
        default: .info
        }
        MEGASdk.setLogLevel(logLevel)
        MEGASdk.setLogToConsole(ProcessInfo.processInfo.environment["MEGASPIKE_LOG"] != nil)
        guard let sdk = MEGASdk(appKey: "", userAgent: "KumoSpike/0.1", basePath: cache.path) else {
            throw SpikeError(description: "MEGASdk init failed")
        }
        self.sdk = sdk
        sdk.add(watcher, queueType: .main)
        timeline.mark("sdk init", "basePath: \(cache.path)")
    }

    func login() async throws {
        guard let email = readLine(), let password = readLine() else {
            throw SpikeError(description: "expected email and password on stdin")
        }
        _ = try await requests.run { _, d in sdk.login(withEmail: email, password: password, delegate: d) }
        timeline.mark("login")
        try await fetchNodes()
        guard let session = sdk.dumpSession() else { throw SpikeError(description: "no session to save") }
        FileManager.default.createFile(atPath: sessionFile.path, contents: Data(session.utf8), attributes: [.posixPermissions: 0o600])
        timeline.mark("session saved", sessionFile.path)
        listRoot()
    }

    func resume(lruSize: UInt64?, walks: Int) async throws {
        if let lruSize {
            MegaApiShim.setLRUCacheSize(lruSize, sdk: sdk)
        }
        try await fastLogin()
        try await fetchNodes()
        listRoot()
        guard let root = sdk.rootNode else { return }
        for _ in 0..<walks {
            let walked = walkTree(from: root)
            timeline.mark("tree walked", "\(walked) nodes visited, \(MegaApiShim.nodes(inLRU: sdk)) in LRU, cap \(lruSize.map(String.init) ?? "none")")
        }
    }

    func seed(folders: Int, filesPerFolder: Int) async throws {
        try await fastLogin()
        try await fetchNodes()
        guard let root = sdk.rootNode, let source = sdk.node(forPath: "/Documents/budget.csv") else {
            throw SpikeError(description: "test account is missing /Documents/budget.csv")
        }
        guard sdk.node(forPath: "/\(seedFolderName)") == nil else {
            throw SpikeError(description: "/\(seedFolderName) already exists; run unseed first")
        }
        let top = try await createFolder(seedFolderName, in: root)
        let first = try await createFolder("folder-0000", in: top)
        _ = try await requests.run(filesPerFolder) { i, d in
            sdk.copy(source, newParent: first, newName: String(format: "file-%04d.csv", i), delegate: d)
        }
        timeline.mark("first folder filled", "\(filesPerFolder) server-side copies")
        // Copying a folder copies its whole subtree in one request.
        _ = try await requests.run(folders - 1) { i, d in
            sdk.copy(first, newParent: top, newName: String(format: "folder-%04d", i + 1), delegate: d)
        }
        timeline.mark("seeded", "\(folders) folders x \(filesPerFolder) files under /\(seedFolderName)")
    }

    /// Lists every node with its handle, size and version count, then Shared with me with
    /// each Shared folder's Access level.
    func tree() async throws {
        try await fastLogin()
        try await fetchNodes()
        if let root = sdk.rootNode { printTree(root, indent: "") }
        let shares = sdk.inShares()
        for index in 0..<shares.size {
            guard let share = shares.node(at: index) else { continue }
            let access = switch sdk.accessLevel(for: share) {
            case .accessRead: "read-only"
            case .accessReadWrite: "read/write"
            case .accessFull: "full access"
            default: "unknown"
            }
            print("Shared folder, \(access), owner \(sdk.userFrom(inShare: share)?.email ?? "?"):")
            printTree(share, indent: "  ")
        }
    }

    func quota() async throws {
        try await fastLogin()
        _ = try await requests.run { _, d in sdk.getAccountDetails(with: d) }
        let transfer = requests.accountTransfer
        timeline.mark("account details", "transfer used \(transfer?.used ?? -1) B of \(transfer?.max ?? -1) B, overquota delay \(sdk.bandwidthOverquotaDelay) s")
    }

    /// Streams each range of one file, one after another or all at once, and reports time to
    /// first byte, throughput, delivery chunks and whether bytes arrived in order.
    func stream(target: String, ranges: [(Int64, Int64)], parallel: Bool, version: Int?, maxSpeed: Int64?, minRate: Int32?, cancelAt: Int64?) async throws {
        let node = try await file(target, version: version)
        if let maxSpeed {
            timeline.mark("max download speed", "\(maxSpeed) B/s, accepted: \(MegaApiShim.setMaxDownloadSpeed(maxSpeed, sdk: sdk))")
        }
        if let minRate {
            MegaApiShim.setStreamingMinimumRate(minRate, sdk: sdk)
        }
        let size = node.size?.int64Value ?? 0
        var probes: [StreamProbe] = []
        for (offset, length) in ranges {
            let start = offset < 0 ? size + offset : offset
            let probe = StreamProbe(offset: start, length: length, cancelAt: cancelAt)
            probes.append(probe)
            sdk.startStreamingNode(node, startPos: NSNumber(value: start), size: NSNumber(value: length), delegate: probe)
            if !parallel { await report(probe) }
        }
        if parallel {
            for probe in probes { await report(probe) }
            let first = probes.map(\.started).min()!
            let last = probes.compactMap(\.lastByte).max() ?? first
            let total = probes.reduce(0) { $0 + $1.received }
            let seconds = (last - first) / .seconds(1)
            timeline.mark("all ranges", "\(formatSize(total)) in \(Int(seconds * 1000)) ms, \(String(format: "%.1f", Double(total) / 1_048_576 / seconds)) MiB/s")
        }
    }

    /// Serves the file from the SDK's local HTTP server for `seconds`, for range requests from
    /// curl. The server reads through the SDK's file service and its cache in `basePath`.
    func serve(target: String, seconds: Int) async throws {
        let node = try await file(target, version: nil)
        guard sdk.httpServerStart(true, port: 0), let url = sdk.httpServerGetLocalLink(node) else {
            throw SpikeError(description: "the HTTP server didn't start")
        }
        print("url \(url.absoluteString)")
        fflush(stdout)
        try await Task.sleep(for: .seconds(seconds))
        let storage = sdk.fileServiceStorageInfo(with: nil)
        timeline.mark("file service", "\(formatSize(Int64(storage?.allocatedSize ?? 0))) allocated, \(formatSize(Int64(storage?.reclaimableSize ?? 0))) reclaimable")
        sdk.httpServerStop()
    }

    /// The file at a path or base64 handle, or one of its older versions.
    private func file(_ target: String, version: Int?) async throws -> MEGANode {
        try await fastLogin()
        try await fetchNodes()
        let found = target.hasPrefix("/") ? sdk.node(forPath: target) : sdk.node(forHandle: MEGASdk.handle(forBase64Handle: target))
        guard var node = found, node.isFile() else { throw SpikeError(description: "no file at \(target)") }
        if let version {
            // versions(for:) lists the current version first.
            let versions = sdk.versions(for: node)
            guard version < versions.size, let older = versions.node(at: version) else {
                throw SpikeError(description: "\(target) has \(versions.size) versions")
            }
            node = older
        }
        timeline.mark("file", "\(node.name ?? "?") \(node.base64Handle ?? "?"), \(node.size?.int64Value ?? 0) B, version \(version ?? 0)")
        return node
    }

    private func report(_ probe: StreamProbe) async {
        await probe.wait()
        let ms = { (instant: ContinuousClock.Instant?) in instant.map { String(Int(($0 - probe.started) / .milliseconds(1))) } ?? "-" }
        let seconds = probe.lastByte.map { ($0 - probe.started) / .seconds(1) } ?? 0
        let streaming = probe.firstByte.flatMap { first in probe.lastByte.map { ($0 - first) / .seconds(1) } } ?? 0
        let mibps = { (seconds: Double) in String(format: "%.1f", Double(probe.received) / 1_048_576 / max(seconds, 0.001)) }
        let sizes = probe.chunks.count <= 8 ? probe.chunks.map { formatSize(Int64($0)) }.joined(separator: " ")
            : "\(formatSize(Int64(probe.chunks.min() ?? 0)))..\(formatSize(Int64(probe.chunks.max() ?? 0)))"
        let finish = probe.finish.map { "\($0.error), state \($0.state)" } ?? "?"
        timeline.mark(
            "range \(formatSize(probe.offset))+\(formatSize(probe.length))",
            "first byte \(ms(probe.firstByte)) ms, last \(ms(probe.lastByte)) ms, \(formatSize(probe.received)) in \(probe.chunks.count) chunks (\(sizes)), "
                + "\(mibps(seconds)) MiB/s overall, " + (probe.chunks.count > 1 ? "\(mibps(streaming)) after the first byte, " : "")
                + "\(probe.outOfOrder == 0 ? "in order" : "\(probe.outOfOrder) out of order"), sha256 \(probe.digest), peak \(String(format: "%.1f", probe.peakFootprint)) MiB, tag \(probe.tag), finish \(finish)"
        )
        for error in probe.temporaryErrors { print("    temporary error: \(error)") }
    }

    func unseed() async throws {
        try await fastLogin()
        try await fetchNodes()
        guard let seeded = sdk.node(forPath: "/\(seedFolderName)") else {
            throw SpikeError(description: "/\(seedFolderName) does not exist")
        }
        _ = try await requests.run { _, d in sdk.remove(seeded, delegate: d) }
        timeline.mark("unseeded", "removed /\(seedFolderName) permanently")
    }

    func logout() async throws {
        try await fastLogin()
        _ = try await requests.run { _, d in sdk.logout(with: d) }
        try FileManager.default.removeItem(at: sessionFile)
        timeline.mark("logged out", "session invalidated; the SDK deleted its cache")
    }

    private func fastLogin() async throws {
        guard let session = try? String(contentsOf: sessionFile, encoding: .utf8) else {
            throw SpikeError(description: "no saved session; run login first")
        }
        _ = try await requests.run { _, d in sdk.fastLogin(withSession: session, delegate: d) }
        timeline.mark("fastLogin")
    }

    private func fetchNodes() async throws {
        _ = try await requests.run { _, d in sdk.fetchNodes(with: d) }
        timeline.mark("fetchNodes", "\(sdk.totalNodes) nodes in account")
        await watcher.wait()
        if let reachedAt = watcher.reachedAt {
            timeline.mark("nodes current", at: reachedAt)
        }
    }

    private func createFolder(_ name: String, in parent: MEGANode) async throws -> MEGANode {
        let handle = try await requests.run { _, d in sdk.createFolder(withName: name, parent: parent, delegate: d) }
        guard let folder = sdk.node(forHandle: handle) else {
            throw SpikeError(description: "created folder \(name) but cannot find it")
        }
        return folder
    }

    private func listRoot() {
        guard let root = sdk.rootNode else { return }
        let children = sdk.children(forParent: root)
        let names = (0..<children.size).compactMap { children.node(at: $0)?.name }
        timeline.mark("root listed", "\(names.count) children: \(names.joined(separator: ", "))")
    }

    private func printTree(_ node: MEGANode, indent: String) {
        let children = sdk.children(forParent: node)
        for index in 0..<children.size {
            guard let child = children.node(at: index) else { continue }
            let handle = child.base64Handle ?? "?"
            if child.isFolder() {
                print("\(indent)\(child.name ?? "?")/  \(handle)")
                printTree(child, indent: indent + "  ")
            } else {
                print("\(indent)\(child.name ?? "?")  \(handle)  \(child.size?.int64Value ?? 0) B  \(sdk.numberOfVersions(for: child)) versions")
            }
        }
    }

    /// Visits every node under `root`, which loads each one into the SDK's node cache.
    private func walkTree(from root: MEGANode) -> Int {
        var visited = 0
        var folders = [root]
        while let folder = folders.popLast() {
            autoreleasepool {
                let children = sdk.children(forParent: folder)
                for index in 0..<children.size {
                    guard let child = children.node(at: index) else { continue }
                    visited += 1
                    if child.isFolder() { folders.append(child) }
                }
            }
        }
        return visited
    }
}

@main
@MainActor
struct Main {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            let spike = try Spike()
            switch args.first {
            case "login":
                try await spike.login()
            case "resume":
                let lru = args.firstIndex(of: "--lru").flatMap { args.indices.contains($0 + 1) ? UInt64(args[$0 + 1]) : nil }
                try await spike.resume(lruSize: lru, walks: args.count { $0 == "--walk" })
            case "seed" where args.count == 3:
                guard let folders = Int(args[1]), let files = Int(args[2]), folders > 0, files > 0 else {
                    throw SpikeError(description: usage)
                }
                try await spike.seed(folders: folders, filesPerFolder: files)
            case "unseed":
                try await spike.unseed()
            case "tree":
                try await spike.tree()
            case "quota":
                try await spike.quota()
            case "serve" where args.count == 3:
                guard let seconds = Int(args[2]) else { throw SpikeError(description: usage) }
                try await spike.serve(target: args[1], seconds: seconds)
            case "stream" where args.count >= 3:
                let value = { (flag: String) in args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
                let ranges = try args.dropFirst(2).filter { $0.contains(":") }.map { text in
                    let parts = text.split(separator: ":")
                    guard parts.count == 2, let offset = parseSize(parts[0]), let length = parseSize(parts[1]), length > 0 else {
                        throw SpikeError(description: usage)
                    }
                    return (offset, length)
                }
                try await spike.stream(
                    target: args[1], ranges: ranges, parallel: args.contains("--parallel"),
                    version: value("--version").flatMap { Int($0) },
                    maxSpeed: value("--max-speed").flatMap { parseSize(Substring($0)) },
                    minRate: value("--min-rate").flatMap { Int32($0) },
                    cancelAt: value("--cancel-at").flatMap { parseSize(Substring($0)) })
            case "logout":
                try await spike.logout()
            default:
                throw SpikeError(description: usage)
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }
}
