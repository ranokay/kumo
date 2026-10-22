import Foundation
import LocalAuthentication
import Security

// usage: KCSpike <file|dp|dp-group|dp-kag> <add|read|attrs|update|delete>
//          [--service <name>] [--group <access group>] [--accessible] [--nosync] [--allow-legacy-ui] [--lacontext]
//
// file      file-based login keychain (no kSecUseDataProtectionKeychain)
// dp        data protection keychain, no access group
// dp-group  data protection keychain, access group 2W2K6387KJ.group.<bundle-id>
// dp-kag    data protection keychain, access group 2W2K6387KJ.<bundle-id>
//
// Every query sets kSecUseAuthenticationUIFail, or with --lacontext an LAContext whose
// interactionNotAllowed is true. Neither stops the file keychain's ACL dialog, so unless
// --allow-legacy-ui is given the process also calls SecKeychainSetUserInteractionAllowed(false),
// and a read that would prompt returns errSecAuthFailed (-25293) instead.

let team = "2W2K6387KJ"
let bundleID = Bundle.main.bundleIdentifier ?? "?"
var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    FileHandle.standardError.write(Data("usage: KCSpike <file|dp|dp-group|dp-kag> <add|read|attrs|update|delete> [flags]\n".utf8))
    exit(2)
}
let mode = args.removeFirst(), op = args.removeFirst()
var service = "kumo-spike-keychain-\(mode)"
var group: String?
var accessible = false, noSync = false, allowLegacyUI = false, laContext = false
while !args.isEmpty {
    switch args.removeFirst() {
    case "--service": service = args.removeFirst()
    case "--group": group = args.removeFirst()
    case "--accessible": accessible = true
    case "--nosync": noSync = true
    case "--allow-legacy-ui": allowLegacyUI = true
    case "--lacontext": laContext = true
    case let other: print("unknown flag \(other)"); exit(2)
    }
}
precondition(service.hasPrefix("kumo-spike-keychain"), "the spike only touches kumo-spike-keychain* items")

let dataProtection: Bool
switch mode {
case "file": dataProtection = false
case "dp": dataProtection = true
case "dp-group": dataProtection = true; group = group ?? "\(team).group.\(bundleID)"
case "dp-kag": dataProtection = true; group = group ?? "\(team).\(bundleID)"
default: print("unknown mode \(mode)"); exit(2)
}
if !allowLegacyUI { SecKeychainSetUserInteractionAllowed(false) }

var query: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword,
    kSecAttrService: service,
    kSecAttrAccount: "account-1",
]
if laContext {
    let context = LAContext()
    context.interactionNotAllowed = true
    query[kSecUseAuthenticationContext] = context
} else {
    query[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
}
if dataProtection { query[kSecUseDataProtectionKeychain] = true }
if let group { query[kSecAttrAccessGroup] = group }

func describe(_ status: OSStatus) -> String {
    (SecCopyErrorMessageString(status, nil) as String?) ?? "?"
}

let start = Date()
var status: OSStatus
var detail = ""
switch op {
case "add":
    query[kSecValueData] = Data("kumo-spike session, written by \(bundleID) build \(buildTag)".utf8)
    if accessible { query[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
    if noSync { query[kSecAttrSynchronizable] = false }
    status = SecItemAdd(query as CFDictionary, nil)
case "read", "attrs":
    query[kSecReturnAttributes] = true
    query[kSecMatchLimit] = kSecMatchLimitOne
    if op == "read" { query[kSecReturnData] = true }
    var result: CFTypeRef?
    status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecSuccess, let item = result as? [String: Any] {
        let keys = [kSecAttrAccessGroup, kSecAttrAccessible, kSecAttrSynchronizable].map { $0 as String }
        detail = keys.map { "\($0)=\(item[$0].map { "\($0)" } ?? "-")" }.joined(separator: " ")
        if let data = item[kSecValueData as String] as? Data {
            detail += " value=\"\(String(decoding: data, as: UTF8.self))\""
        }
    }
case "update":
    let change = [kSecValueData: Data("kumo-spike session, overwritten by \(bundleID) build \(buildTag)".utf8)]
    status = SecItemUpdate(query as CFDictionary, change as CFDictionary)
case "delete":
    status = SecItemDelete(query as CFDictionary)
default:
    print("unknown op \(op)"); exit(2)
}
let ms = Int(Date().timeIntervalSince(start) * 1000)
print("\(bundleID) build=\(buildTag) mode=\(mode) op=\(op) service=\(service) group=\(group ?? "-")"
      + "\(accessible ? " accessible=AfterFirstUnlockThisDeviceOnly" : "")\(noSync ? " sync=false" : "")"
      + "\(laContext ? " lacontext" : "")\(allowLegacyUI ? " legacy-ui-allowed" : "")"
      + " -> \(status) (\(describe(status))) \(ms)ms\(detail.isEmpty ? "" : "\n    \(detail)")")
exit(status == errSecSuccess ? 0 : 1)
