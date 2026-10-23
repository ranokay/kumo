import CoreGraphics
import Foundation
import ImageIO
import MEGASdk
import MegaApiShim
import UniformTypeIdentifiers

// `thumbs` subcommands, for "What thumbnails does MEGA keep for a file?" (#39).
// A node is a Cloud Drive path such as /Photos/2025/Trip/IMG_0001.jpg, or in:<Shared folder>/<path>.
//
//   thumbs list                         every file with its thumbnail and preview flags and file attributes
//   thumbs fetch [--serial] [--preview] [--rounds n] [--count]
//                                       fetches every thumbnail (and preview) the Account can see and times it
//   thumbs upload <kind> <folder>       uploads a generated jpg, tall, small, png, heic, pdf or txt
//                                       into <folder>, creating its last component, then reports its attributes
//   thumbs get <node>                   fetches one node's thumbnail and preview
//   thumbs set <node>                   attaches a generated 200x200 JPEG as the node's thumbnail
//   thumbs download <node>              downloads the node, then watches its file attributes for 20 s
//   thumbs rm <node>                    deletes the node permanently

/// Bridges one transfer to async/await. The wrapper calls transfer delegates on the main queue.
@MainActor
final class TransferWaiter: NSObject, MEGATransferDelegate {
    private var continuation: CheckedContinuation<UInt64, Error>?

    func run(_ start: (TransferWaiter) -> Void) async throws -> UInt64 {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            start(self)
        }
    }

    nonisolated func onTransferFinish(_ api: MEGASdk, transfer: MEGATransfer, error: MEGAError) {
        let handle = transfer.nodeHandle
        let failure = error.type == .apiOk ? nil : MegaError(code: error.type.rawValue, name: error.name)
        MainActor.assumeIsolated {
            guard let continuation else { return }
            self.continuation = nil
            if let failure { continuation.resume(throwing: failure) } else { continuation.resume(returning: handle) }
        }
    }
}

/// Counts SDK log lines that mark file-attribute traffic. Needs the log level at max.
final class FileAttributeLog: NSObject, MEGALoggerDelegate, @unchecked Sendable {
    static let markers = [
        "\"a\":\"ufa\"", "\"a\":\"pfa\"", "Getting fresh download URL", "Using cached download URL",
        "Getting file attribute", "Error getting file attr", "Timeout getting file attr",
        "Restoration of file attributes", "File attribute uploaded OK", "Attaching file attribute",
        "Creating thumb/preview", "Media file correctly processed", "Unable to process media file",
        "Error generating best representation",
    ]
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func log(withTime time: String, logLevel: MEGALogLevel, source: String, message: String) {
        lock.lock(); defer { lock.unlock() }
        for marker in Self.markers {
            let hits = message.components(separatedBy: marker).count - 1
            if hits > 0 { counts[marker, default: 0] += hits }
        }
    }

    func drain() -> String {
        lock.lock(); defer { lock.unlock() }
        let summary = counts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        counts.removeAll()
        return summary.isEmpty ? "no file-attribute log lines" : summary
    }
}

extension Spike {
    func thumbs(_ args: [String]) async throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let log = FileAttributeLog()
        if args.contains("--count") {
            MEGASdk.setLogLevel(.max)
            sdk.add(log)
        }
        try await fastLogin()
        try await fetchNodes()
        switch args.first {
        case "list":
            listFiles()
        case "fetch":
            let rounds = args.firstIndex(of: "--rounds").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 1
            for round in 1...rounds {
                try await fetchAll(serial: args.contains("--serial"), previews: args.contains("--preview"), round: round)
                if args.contains("--count") { timeline.mark("fa traffic", log.drain()) }
            }
        case "upload" where args.count >= 3:
            try await upload(kind: args[1], folder: args[2])
        case "get" where args.count >= 2:
            try await getOne(resolve(args[1]))
        case "set" where args.count >= 2:
            try await setThumbnail(resolve(args[1]))
        case "download" where args.count >= 2:
            try await download(resolve(args[1]))
        case "rm" where args.count >= 2:
            let node = try resolve(args[1])
            _ = try await requests.run { _, d in sdk.remove(node, delegate: d) }
            timeline.mark("removed", args[1])
        default:
            throw SpikeError(description: usage)
        }
        if args.contains("--count") { timeline.mark("fa traffic", log.drain()) }
    }

    // MARK: - Nodes

    func resolve(_ path: String) throws -> MEGANode {
        if path.hasPrefix("in:") {
            var parts = path.dropFirst(3).split(separator: "/", maxSplits: 1).map(String.init)
            let shares = sdk.inShares()
            guard let share = (0..<shares.size).compactMap({ shares.node(at: $0) }).first(where: { $0.name == parts.first }) else {
                throw SpikeError(description: "no Shared folder named \(parts.first ?? "")")
            }
            parts.removeFirst()
            guard let rest = parts.first, !rest.isEmpty else { return share }
            guard let node = sdk.node(forPath: rest, node: share) else { throw SpikeError(description: "no node at \(path)") }
            return node
        }
        guard let node = sdk.node(forPath: path) else { throw SpikeError(description: "no node at \(path)") }
        return node
    }

    /// Every file under the Cloud Drive root and each Shared folder, with a display path.
    func allFiles() -> [(path: String, node: MEGANode)] {
        var roots: [(String, MEGANode)] = []
        if let root = sdk.rootNode { roots.append(("", root)) }
        let shares = sdk.inShares()
        for index in 0..<shares.size {
            if let share = shares.node(at: index) { roots.append(("in:\(share.name ?? "?")", share)) }
        }
        var files: [(String, MEGANode)] = []
        for (prefix, root) in roots {
            var stack = [(prefix, root)]
            while let (path, folder) = stack.popLast() {
                let children = sdk.children(forParent: folder)
                for index in 0..<children.size {
                    guard let child = children.node(at: index) else { continue }
                    let childPath = "\(path)/\(child.name ?? "?")"
                    if child.isFolder() { stack.append((childPath, child)) } else { files.append((childPath, child)) }
                }
            }
        }
        return files.sorted { $0.0 < $1.0 }
    }

    func describe(_ node: MEGANode) -> String {
        let me = sdk.myUser?.handle
        let access = ["unknown", "read", "read/write", "full", "owner"][Int(sdk.accessLevel(for: node).rawValue) + 1]
        let size = node.size?.int64Value ?? 0
        return "\(size) B, thumb \(node.hasThumbnail() ? "yes" : "no"), preview \(node.hasPreview() ? "yes" : "no"), " +
            "uploader \(node.owner == me ? "me" : "other"), access \(access), fa \(MegaApiShim.fileAttributes(node) ?? "-")"
    }

    func listFiles() {
        let files = allFiles()
        for (path, node) in files { print("\(path)  |  \(describe(node))") }
        timeline.mark("listed", "\(files.count) files, \(files.count { $0.node.hasThumbnail() }) with thumbnails, \(files.count { $0.node.hasPreview() }) with previews")
    }

    // MARK: - Fetching

    func fetchAll(serial: Bool, previews: Bool, round: Int) async throws {
        let dir = workDir.appending(path: "fa-\(round)")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cacheBefore = cacheListing()
        var jobs: [(path: String, node: MEGANode, type: Int)] = []
        for (path, node) in allFiles() {
            if node.hasThumbnail() { jobs.append((path, node, 0)) }
            if previews && node.hasPreview() { jobs.append((path, node, 1)) }
        }
        func destination(_ job: (path: String, node: MEGANode, type: Int)) -> String {
            dir.appending(path: "\(job.node.base64Handle ?? "x")-\(job.type)").path
        }
        func start(_ job: (path: String, node: MEGANode, type: Int), _ d: Requests) {
            if job.type == 0 {
                sdk.getThumbnailNode(job.node, destinationFilePath: destination(job), delegate: d)
            } else {
                sdk.getPreviewNode(job.node, destinationFilePath: destination(job), delegate: d)
            }
        }
        let began = ContinuousClock.now
        if serial {
            for job in jobs {
                let t0 = ContinuousClock.now
                do {
                    _ = try await requests.run { _, d in start(job, d) }
                    print(String(format: "%7.0f ms  ", (ContinuousClock.now - t0) / .milliseconds(1)) + "\(job.type == 0 ? "thumb  " : "preview") \(job.path)  \(analyse(destination(job)))")
                } catch {
                    print(String(format: "%7.0f ms  ", (ContinuousClock.now - t0) / .milliseconds(1)) + "\(job.type == 0 ? "thumb  " : "preview") \(job.path)  error \(error)")
                }
            }
        } else {
            do {
                _ = try await requests.run(jobs.count) { i, d in start(jobs[i], d) }
            } catch {
                print("at least one fetch failed: \(error)")
            }
            for job in jobs { print("\(job.type == 0 ? "thumb  " : "preview") \(job.path)  \(analyse(destination(job)))") }
        }
        let total = (ContinuousClock.now - began) / .milliseconds(1)
        timeline.mark("round \(round) fetched", String(format: "%d attributes in %.0f ms, %@", jobs.count, total, serial ? "one at a time" : "all at once"))
        let added = cacheListing().subtracting(cacheBefore)
        timeline.mark("cache check", added.isEmpty ? "no new files in the SDK's basePath" : "new in basePath: \(added.sorted())")
    }

    func cacheListing() -> Set<String> {
        let cache = sessionFile.deletingLastPathComponent().appending(path: "cache")
        let items = FileManager.default.enumerator(atPath: cache.path)?.allObjects as? [String] ?? []
        return Set(items)
    }

    /// Format, pixel size, byte count and trailing bytes after the image's end marker.
    func analyse(_ path: String) -> String {
        guard let data = FileManager.default.contents(atPath: path) else { return "no file" }
        let bytes = [UInt8](data)
        var format = "unknown"
        var trailing = 0
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            format = "JPEG"
            if let end = (0..<(bytes.count - 1)).last(where: { bytes[$0] == 0xFF && bytes[$0 + 1] == 0xD9 }) {
                trailing = bytes.count - end - 2
            }
        } else if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            format = "PNG"
            if let end = (0..<max(0, bytes.count - 7)).last(where: { bytes[$0..<$0 + 4] == [0x49, 0x45, 0x4E, 0x44] }) {
                trailing = bytes.count - end - 8
            }
        }
        var pixels = "?"
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int {
            pixels = "\(w)x\(h)"
        }
        return "\(format) \(pixels), \(data.count) B, \(trailing) B after end marker"
    }

    func getOne(_ node: MEGANode) async throws {
        timeline.mark("node", describe(node))
        for type in [0, 1] {
            let path = workDir.appending(path: "\(node.base64Handle ?? "x")-\(type)").path
            let t0 = ContinuousClock.now
            do {
                _ = try await requests.run { _, d in
                    if type == 0 {
                        sdk.getThumbnailNode(node, destinationFilePath: path, delegate: d)
                    } else {
                        sdk.getPreviewNode(node, destinationFilePath: path, delegate: d)
                    }
                }
                timeline.mark(type == 0 ? "thumbnail" : "preview", String(format: "%.0f ms, ", (ContinuousClock.now - t0) / .milliseconds(1)) + analyse(path))
            } catch {
                timeline.mark(type == 0 ? "thumbnail" : "preview", "error \(error)")
            }
        }
    }

    // MARK: - Uploading and attaching

    func upload(kind: String, folder: String) async throws {
        let parentPath = (folder as NSString).deletingLastPathComponent
        let leaf = (folder as NSString).lastPathComponent
        let target: MEGANode
        if let existing = try? resolve(folder) {
            target = existing
        } else {
            let parent = try resolve(parentPath.isEmpty ? "/" : parentPath)
            target = try await createFolder(leaf, in: parent)
            timeline.mark("folder created", folder)
        }
        let file = try makeSample(kind)
        let waiter = TransferWaiter()
        let t0 = ContinuousClock.now
        let handle = try await waiter.run { w in
            sdk.startUpload(withLocalPath: file.path, parent: target, cancelToken: nil, options: MEGAUploadOptions(), delegate: w)
        }
        timeline.mark("uploaded", String(format: "%@ in %.0f ms", file.lastPathComponent, (ContinuousClock.now - t0) / .milliseconds(1)))
        guard let node = sdk.node(forHandle: handle) else { throw SpikeError(description: "uploaded node not found") }
        timeline.mark("node", describe(node))
        if node.hasThumbnail() || node.hasPreview() { try await getOne(node) }
    }

    func setThumbnail(_ node: MEGANode) async throws {
        timeline.mark("before", describe(node))
        let image = render(width: 200, height: 200, alpha: false, hue: 0.8)
        let file = workDir.appending(path: "set-thumbnail.jpg")
        try write(image, to: file, type: .jpeg)
        do {
            _ = try await requests.run { _, d in sdk.setThumbnailNode(node, sourceFilePath: file.path, delegate: d) }
            timeline.mark("setThumbnail", "ok")
        } catch {
            timeline.mark("setThumbnail", "error \(error)")
        }
        try await Task.sleep(for: .seconds(3))
        if let fresh = sdk.node(forHandle: node.handle) { timeline.mark("after", describe(fresh)) }
    }

    func download(_ node: MEGANode) async throws {
        timeline.mark("before", describe(node))
        let dir = workDir.appending(path: "dl")
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let waiter = TransferWaiter()
        let t0 = ContinuousClock.now
        _ = try await waiter.run { w in
            sdk.startDownloadNode(node, localPath: dir.path + "/", fileName: nil, appData: nil, startFirst: true, cancelToken: nil,
                                  collisionCheck: .fingerprint, collisionResolution: .newWithN, delegate: w)
        }
        timeline.mark("downloaded", String(format: "%.0f ms", (ContinuousClock.now - t0) / .milliseconds(1)))
        let before = MegaApiShim.fileAttributes(node)
        for _ in 0..<20 {
            try await Task.sleep(for: .seconds(1))
            if let fresh = sdk.node(forHandle: node.handle), MegaApiShim.fileAttributes(fresh) != before {
                timeline.mark("attributes changed", describe(fresh))
                return
            }
        }
        timeline.mark("after 20 s", "file attributes unchanged")
    }

    // MARK: - Sample files

    func makeSample(_ kind: String) throws -> URL {
        let stamp = Int(Date().timeIntervalSince1970)
        switch kind {
        case "jpg": return try sample(render(width: 1600, height: 1200, alpha: false, hue: 0.1), "landscape-\(stamp).jpg", .jpeg)
        case "tall": return try sample(render(width: 600, height: 2000, alpha: false, hue: 0.3), "tall-\(stamp).jpg", .jpeg)
        case "small": return try sample(render(width: 120, height: 90, alpha: false, hue: 0.5), "small-\(stamp).jpg", .jpeg)
        case "png": return try sample(render(width: 800, height: 600, alpha: true, hue: 0.6), "alpha-\(stamp).png", .png)
        case "heic": return try sample(render(width: 1600, height: 1200, alpha: false, hue: 0.9), "photo-\(stamp).heic", .heic)
        case "pdf":
            let url = workDir.appending(path: "page-\(stamp).pdf")
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { throw SpikeError(description: "no PDF context") }
            context.beginPDFPage(nil)
            context.draw(render(width: 595, height: 842, alpha: false, hue: 0.2), in: box)
            context.endPDFPage()
            context.closePDF()
            return url
        case "txt":
            let url = workDir.appending(path: "note-\(stamp).txt")
            try Data("Kumo thumbnail test \(stamp)\n".utf8).write(to: url)
            return url
        default:
            throw SpikeError(description: "unknown kind \(kind); use jpg, tall, small, png, heic, pdf or txt")
        }
    }

    func sample(_ image: CGImage, _ name: String, _ type: UTType) throws -> URL {
        let url = workDir.appending(path: name)
        try write(image, to: url, type: type)
        return url
    }

    func write(_ image: CGImage, to url: URL, type: UTType) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw SpikeError(description: "cannot write \(type.identifier)")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw SpikeError(description: "cannot finalize \(url.lastPathComponent)") }
    }

    /// A gradient with a few shapes, so a crop or scale is visible. With alpha, the corners are transparent.
    func render(width: Int, height: Int, alpha: Bool, hue: CGFloat) -> CGImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        if alpha { context.clear(bounds); context.addEllipse(in: bounds); context.clip() }
        let colors = [CGColor(red: hue, green: 0.4, blue: 1 - hue, alpha: 1), CGColor(red: 1 - hue, green: 0.9, blue: hue, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: width, y: height), options: [])
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        // A random patch makes each file unique, so the SDK uploads it instead of copying an identical node.
        context.setFillColor(CGColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: max(8, width / 10), height: max(8, height / 10)))
        let side = CGFloat(min(width, height)) / 4
        for i in 0..<4 {
            context.fill(CGRect(x: CGFloat(i) * CGFloat(width) / 4 + 4, y: CGFloat(height) / 2 - side / 2, width: side / 2, height: side))
        }
        return context.makeImage()!
    }
}
