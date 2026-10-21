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
            "UTTypeConformsTo": [art.emboss ? "com.apple.icon-decoration.emboss" : "com.apple.icon-decoration.badge"],
            "UTTypeIconFile": "\(art.name).icns",
            "UTTypeIcons": ["UTTypeIconFile": "\(art.name).icns"],
        ]
    } + stackArt.map { s -> [String: Any] in
        [
            "UTTypeIdentifier": badgeUTIPrefix + "stack." + s.name,
            "UTTypeDescription": "Kumo prototype badge: \(s.name)",
            "UTTypeConformsTo": ["com.apple.icon-decoration.badge"],
            "UTTypeIconFile": "stack-\(s.name).icns",
            "UTTypeIcons": ["UTTypeIconFile": "stack-\(s.name).icns"],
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
        "NSFileProviderDecorations": Deco.allCases.map(\.plist) + stackArt.map(\.plist),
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

func bitmap(_ px: Int, _ draw: (CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(CGFloat(px))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func glyph(_ art: BadgeArt, fitting side: CGFloat, centredIn rect: NSRect) {
    let config = NSImage.SymbolConfiguration(pointSize: 100, weight: .semibold)
        .applying(NSImage.SymbolConfiguration(paletteColors: [art.emboss ? .black : .white]))
    let image = NSImage(systemSymbolName: art.symbol, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
    // Fit the longer side, so wide and tall symbols read the same size.
    let fit = side / max(image.size.width, image.size.height)
    let g = NSSize(width: image.size.width * fit, height: image.size.height * fit)
    image.draw(in: NSRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2, width: g.width, height: g.height))
}

func disc(_ art: BadgeArt, _ rect: NSRect) {
    NSGradient(starting: rgb(art.colors.0), ending: rgb(art.colors.1))!.draw(in: NSBezierPath(ovalIn: rect), angle: -90)
}

/// A badge like the system's: a gradient circle with a white glyph, or a dark glyph alone for embossing.
/// Finder draws every badge in a slot of fixed size, so the circle fills the whole canvas.
func png(_ art: BadgeArt, _ px: Int) -> Data {
    bitmap(px) { s in
        let rect = NSRect(x: 0, y: 0, width: s, height: s)
        if !art.emboss { disc(art, rect.insetBy(dx: 0.5, dy: 0.5)) }
        glyph(art, fitting: s * (art.emboss ? 0.8 : 0.6), centredIn: rect)
    }
}

/// The front badge at the bottom left, the back badge's circle peeking out at the top right, a clear gap between.
func png(_ stack: StackArt, _ px: Int) -> Data {
    bitmap(px) { s in
        let d = s * 0.84
        let front = NSRect(x: 0, y: 0, width: d, height: d)
        disc(stack.back, NSRect(x: s - d, y: s - d, width: d, height: d))
        NSGraphicsContext.current!.compositingOperation = .clear
        NSBezierPath(ovalIn: front.insetBy(dx: -s * 0.05, dy: -s * 0.05)).fill()
        NSGraphicsContext.current!.compositingOperation = .sourceOver
        disc(stack.front, front)
        glyph(stack.front, fitting: d * 0.6, centredIn: front)
    }
}

let badges = out.appendingPathComponent("badges")
try FileManager.default.createDirectory(at: badges, withIntermediateDirectories: true)
func icns(_ name: String, _ render: (Int) -> Data) throws {
    let set = badges.appendingPathComponent("\(name).iconset")
    try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
    for base in [16, 32, 128, 256, 512] {
        try render(base).write(to: set.appendingPathComponent("icon_\(base)x\(base).png"))
        try render(base * 2).write(to: set.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    p.arguments = ["-c", "icns", set.path, "-o", badges.appendingPathComponent("\(name).icns").path]
    try p.run()
    p.waitUntilExit()
    try FileManager.default.removeItem(at: set)
}

for art in badgeArt { try icns(art.name) { png(art, $0) } }
for stack in stackArt { try icns("stack-" + stack.name) { png(stack, $0) } }
print("wrote AppInfo.plist, ExtInfo.plist and \(badgeArt.count + stackArt.count) badges to \(out.path)")
