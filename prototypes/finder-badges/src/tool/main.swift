// PROTOTYPE, throwaway build tool: writes both Info.plists from Spec.swift and renders
// variant B's badge artwork. Usage: Tool <out-dir>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])

func writePlist(_ dict: [String: Any], _ name: String) throws {
    let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    try data.write(to: out.appendingPathComponent(name))
}

let bundleBasics: [String: Any] = ["CFBundleVersion": "1", "CFBundleShortVersionString": "0.1", "LSMinimumSystemVersion": "26.0"]

try writePlist(bundleBasics.merging([
    "CFBundleIdentifier": appBundleID,
    "CFBundleExecutable": "KumoBadgesProto",
    "CFBundleName": "Kumo Badges Prototype",
    "CFBundlePackageType": "APPL",
    "LSUIElement": true,
    "UTExportedTypeDeclarations": badgeArt.map { art -> [String: Any] in
        [
            "UTTypeIdentifier": badgeUTIPrefix + art.name,
            "UTTypeDescription": "Kumo prototype badge: \(art.name)",
            "UTTypeConformsTo": ["com.apple.icon-decoration.badge"],
            "UTTypeIconFile": "\(art.name).icns",
            "UTTypeIcons": ["UTTypeIconFile": "\(art.name).icns"],
        ]
    },
]) { $1 }, "AppInfo.plist")

try writePlist(bundleBasics.merging([
    "CFBundleIdentifier": extBundleID,
    "CFBundleExecutable": "KumoBadgesExt",
    "CFBundleName": "KumoBadgesExt",
    "CFBundlePackageType": "XPC!",
    "NSExtension": [
        "NSExtensionPointIdentifier": "com.apple.fileprovider-nonui",
        "NSExtensionPrincipalClass": "KumoBadgesExt.Ext",
        "NSExtensionFileProviderDocumentGroup": groupID,
        "NSExtensionFileProviderSupportsEnumeration": true,
        "NSFileProviderDecorations": Deco.allCases.map(\.plist),
        "NSExtensionFileProviderActions": actions.map {
            [
                "NSExtensionFileProviderActionIdentifier": $0.id,
                "NSExtensionFileProviderActionName": $0.name,
                "NSExtensionFileProviderActionActivationRule": $0.rule,
            ]
        },
        "NSFileProviderUserInteractions": interactions,
    ] as [String: Any],
]) { $1 }, "ExtInfo.plist")

func rgb(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Draws a badge like the system's: a gradient circle with a white glyph, or a dark glyph alone for embossing.
func png(_ art: BadgeArt, _ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    if !art.emboss {
        let inset = s * 0.04
        let circle = NSBezierPath(ovalIn: NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset))
        NSGradient(starting: rgb(art.colors.0), ending: rgb(art.colors.1))!.draw(in: circle, angle: -90)
    }
    let config = NSImage.SymbolConfiguration(pointSize: s * (art.emboss ? 0.6 : 0.46), weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [art.emboss ? .black : .white]))
    let glyph = NSImage(systemSymbolName: art.symbol, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    let g = glyph.size
    glyph.draw(in: NSRect(x: (s - g.width) / 2, y: (s - g.height) / 2, width: g.width, height: g.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let badges = out.appendingPathComponent("badges")
try FileManager.default.createDirectory(at: badges, withIntermediateDirectories: true)
for art in badgeArt {
    let set = badges.appendingPathComponent("\(art.name).iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try png(art, base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
        try png(art, base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", set.path, "-o", badges.appendingPathComponent("\(art.name).icns").path]
    try p.run()
    p.waitUntilExit()
    try FileManager.default.removeItem(at: set)
}
print("wrote AppInfo.plist, ExtInfo.plist and \(badgeArt.count) badges to \(out.path)")
