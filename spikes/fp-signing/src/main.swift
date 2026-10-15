import FileProvider
import Foundation

let domain = NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("spike"), displayName: "FPSpike")
let done = DispatchSemaphore(value: 0)
if CommandLine.arguments.contains("--remove") {
    NSFileProviderManager.remove(domain) { print("remove:", $0.map { "\($0)" } ?? "ok"); done.signal() }
} else {
    NSFileProviderManager.add(domain) { print("add:", $0.map { "\($0)" } ?? "ok"); done.signal() }
}
done.wait()
