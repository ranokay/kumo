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
           MegaSpike logout
           MegaSpike thumbs <list | fetch [--serial] [--preview] | upload <kind> <folder> | get <node> |
                             set <node> | download <node> | rm <node>>   (see Thumbs.swift)
    MEGASPIKE_DIR picks the folder in the app group (default megaspike); MEGASPIKE_LOG=1 or max logs to the console.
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
        MainActor.assumeIsolated { finish(handle: handle, failure: failure) }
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
        guard event.type == .nodesCurrent else { return }
        let now = ContinuousClock.now
        MainActor.assumeIsolated {
            reachedAt = reachedAt ?? now
            waiters.forEach { $0.resume() }
            waiters.removeAll()
        }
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
    let workDir: URL

    init() throws {
        guard let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            throw SpikeError(description: "no app-group container for \(groupID)")
        }
        let dir = ProcessInfo.processInfo.environment["MEGASPIKE_DIR"] ?? "megaspike"
        let cache = group.appending(path: "\(dir)/cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        sessionFile = group.appending(path: "\(dir)/session")
        workDir = group.appending(path: "\(dir)/work")

        timeline.mark("start", ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"].map { "sandbox: \($0)" } ?? "not sandboxed")
        let logSetting = ProcessInfo.processInfo.environment["MEGASPIKE_LOG"]
        MEGASdk.setLogLevel(logSetting == nil ? .fatal : logSetting == "max" ? .max : .info)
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

    func fastLogin() async throws {
        guard let session = try? String(contentsOf: sessionFile, encoding: .utf8) else {
            throw SpikeError(description: "no saved session; run login first")
        }
        _ = try await requests.run { _, d in sdk.fastLogin(withSession: session, delegate: d) }
        timeline.mark("fastLogin")
    }

    func fetchNodes() async throws {
        _ = try await requests.run { _, d in sdk.fetchNodes(with: d) }
        timeline.mark("fetchNodes", "\(sdk.totalNodes) nodes in account")
        await watcher.wait()
        if let reachedAt = watcher.reachedAt {
            timeline.mark("nodes current", at: reachedAt)
        }
    }

    func createFolder(_ name: String, in parent: MEGANode) async throws -> MEGANode {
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
            case "logout":
                try await spike.logout()
            case "thumbs":
                try await spike.thumbs(Array(args.dropFirst()))
            default:
                throw SpikeError(description: usage)
            }
        } catch {
            FileHandle.standardError.write(Data("error: \(error)\n".utf8))
            exit(1)
        }
    }
}
