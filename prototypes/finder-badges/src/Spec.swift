// PROTOTYPE, throwaway. The three variants: their badges, Finder actions and move alerts.
// The build tool turns this into the Info.plists; the extension reads the decoration ids.
import Foundation

// The system caches a badge type's icon by identifier, so new artwork needs a new identifier.
let badgeUTIPrefix = "dev.ranokay.kumoproto.badge.v2."

/// Custom badge artwork for variant B, rendered from SF Symbols into .icns at build time.
struct BadgeArt {
    let name: String
    let symbol: String
    let colors: (UInt32, UInt32)  // top and bottom of the circle's gradient
    // FolderBadge art. Conforming to com.apple.icon-decoration.badge drew it as a small black corner glyph,
    // not an emboss, so this art conforms to com.apple.icon-decoration.emboss instead.
    var emboss = false
}

let badgeArt = [
    BadgeArt(name: "kept", symbol: "arrow.down.to.line", colors: (0x9C8CF0, 0x6A55D6)),
    BadgeArt(name: "link", symbol: "link", colors: (0x5AA9FF, 0x2F6FE0)),
    BadgeArt(name: "conflict", symbol: "exclamationmark", colors: (0xFFC94D, 0xF29D0A)),
    BadgeArt(name: "readonly", symbol: "eye.fill", colors: (0xB8B8BE, 0x7E7E86)),
    BadgeArt(name: "addonly", symbol: "tray.and.arrow.down.fill", colors: (0x5FD3C4, 0x1E9E8E)),
    BadgeArt(name: "full", symbol: "pencil", colors: (0x6BD47A, 0x2E9E46)),
    BadgeArt(name: "recovered", symbol: "lifepreserver", colors: (0, 0), emboss: true),
]

func art(_ name: String) -> BadgeArt { badgeArt.first { $0.name == name }! }

/// Variant B's corner badge states in priority order. An item with one state shows its badge; an item with
/// several shows a stacked badge, the first state in front and the second peeking out behind it.
let cornerStates = ["kept", "conflict", "link", "readonly", "addonly", "full"]
let cornerLabels = [
    "kept": "Kept downloaded", "conflict": "Conflicted copy", "link": "Public link",
    "readonly": "Shared folder: read-only", "addonly": "Shared folder: read/write, add only", "full": "Shared folder: full access",
]

struct StackArt {
    let front: BadgeArt
    let back: BadgeArt
    var name: String { "\(front.name)-\(back.name)" }
    var decorationID: String { extBundleID + ".b.stack." + name }

    // Its hover label lists every state, read from the item's userInfo.
    var plist: [String: Any] {
        ["Identifier": decorationID, "Category": "Badge", "BadgeImageType": badgeUTIPrefix + "stack." + name,
         "Label": ["NSStringFormat": "%@", "NSStringFormatValues": ["item.userInfo.bl"]]]
    }
}

// The three Access levels never meet, so only kept, conflict and link can stand in front.
let stackArt = cornerStates.prefix(3).enumerated().flatMap { i, front in
    cornerStates.dropFirst(i + 1).map { StackArt(front: art(front), back: art($0)) }
}

enum Deco: String, CaseIterable {
    case aKept = "a.kept"
    case bKept = "b.kept", bLink = "b.link", bConflict = "b.conflict"
    case bReadOnly = "b.readonly", bAddOnly = "b.addonly", bFull = "b.full"
    case bRecovered = "b.recovered"
    case cKept = "c.kept", cConflict = "c.conflict"
    case cShare = "c.share", cAddedBy = "c.addedby", cSharedByYou = "c.sharedbyyou", cLink = "c.link", cRecovered = "c.recovered"
    case cStatus = "c.status"

    var id: String { extBundleID + "." + rawValue }

    var plist: [String: Any] {
        func badge(_ type: String, _ label: String, category: String = "Badge") -> [String: Any] {
            ["Identifier": id, "Category": category, "BadgeImageType": type, "Label": ["NSStringFormat": label]]
        }
        func text(_ format: String, _ values: [String] = [], category: String = "Sharing") -> [String: Any] {
            ["Identifier": id, "Category": category, "Label": ["NSStringFormat": format, "NSStringFormatValues": values]]
        }
        switch self {
        case .aKept: return badge("com.apple.icon-decoration.badge.pinned", "Kept downloaded")
        case .bKept: return badge(badgeUTIPrefix + "kept", "Kept downloaded")
        case .bLink: return badge(badgeUTIPrefix + "link", "Has a public link")
        case .bConflict: return badge(badgeUTIPrefix + "conflict", "Conflicted copy")
        case .bReadOnly: return badge(badgeUTIPrefix + "readonly", "Shared folder, read-only")
        case .bAddOnly: return badge(badgeUTIPrefix + "addonly", "Shared folder, read/write: you can add files but not change them")
        case .bFull: return badge(badgeUTIPrefix + "full", "Shared folder, full access")
        case .bRecovered: return badge(badgeUTIPrefix + "recovered", "Recovered files", category: "FolderBadge")
        case .cKept: return badge("com.apple.icon-decoration.badge.pinned", "Kept downloaded")
        case .cConflict: return badge("com.apple.icon-decoration.badge.warning", "Conflicted copy")
        case .cShare: return text("%@ · %@", ["item.userInfo.own", "item.userInfo.accl"])
        case .cAddedBy: return text("Added by %@", ["item.userInfo.addby"])
        case .cSharedByYou: return text("Shared by you")
        case .cLink: return text("Public link")
        case .cRecovered: return text("Couldn’t upload in place")
        // Undocumented category, copied from iCloud Drive's Info.plist ("12 GB available on iCloud").
        case .cStatus: return text("%@ available on MEGA", ["parentItem.userInfo.q"], category: "FolderStatus")
        }
    }
}

struct Action {
    let key: String
    let name: String
    let rule: String
    var id: String { extBundleID + "." + key }
}

private func onAny(_ variant: String, _ cond: String? = nil) -> String {
    let c = cond.map { " AND \($0)" } ?? ""
    return "SUBQUERY(fileproviderItems, $i, $i.userInfo.v == \"\(variant)\"\(c)).@count > 0"
}

// Subscripting a dotted key that's missing throws inside NSPredicate, so test for its presence.
private let canKeep = #"$i.userInfo.kdm != YES AND NOT ("kd.inherited" IN $i.inheritedUserInfo.@allKeys)"#
private let isMarked = "$i.userInfo.kdm == YES"

let actions = [
    Action(key: "a.keep", name: "Keep Downloaded", rule: onAny("A", canKeep)),
    Action(key: "a.stop", name: "Stop Keeping Downloaded", rule: onAny("A", isMarked)),
    Action(key: "a.copylink", name: "Copy Link", rule: onAny("A", "$i.userInfo.cl == YES")),
    Action(key: "a.refresh", name: "Refresh", rule: onAny("A")),

    Action(key: "b.keep", name: "Keep Downloaded", rule: onAny("B", canKeep)),
    Action(key: "b.stop", name: "Stop Keeping Downloaded", rule: onAny("B", isMarked)),
    Action(key: "b.getlink", name: "Get Link", rule: onAny("B", "$i.userInfo.cl == YES")),
    Action(key: "b.removelink", name: "Remove Link", rule: onAny("B", "$i.userInfo.lk == YES")),
    Action(key: "b.share", name: "Share Folder on mega.nz…", rule: onAny("B", "$i.userInfo.cs == YES")),
    Action(key: "b.versions", name: "Version History on mega.nz…", rule: onAny("B", "$i.userInfo.hv == YES")),
    Action(key: "b.web", name: "Show on mega.nz", rule: onAny("B")),
    Action(key: "b.refresh", name: "Refresh", rule: onAny("B")),

    Action(key: "c.keep", name: "Keep Downloaded", rule: onAny("C", canKeep)),
    Action(key: "c.stop", name: "Stop Keeping Downloaded", rule: onAny("C", isMarked)),
    Action(key: "c.copylink", name: "Copy MEGA Link", rule: onAny("C", "$i.userInfo.cl == YES")),
    Action(key: "c.web", name: "Show on mega.nz", rule: onAny("C")),
    Action(key: "c.refresh", name: "Refresh from MEGA", rule: onAny("C")),
]

// MARK: Alerts

private func alert(_ title: String, _ titleValues: [String], _ sub: String, _ subValues: [String],
                   continue cont: String, destructive: Bool = false) -> [String: Any] {
    [
        "LocalizedTitle": ["NSStringFormat": title, "NSStringFormatValues": titleValues],
        "LocalizedSubTitle": ["NSStringFormat": sub, "NSStringFormatValues": subValues],
        "LocalizedRecoveryOptions": ["Continue": cont, "Cancel": "Cancel"],
        "RecoveryOptions": ["Destructive": destructive],
    ]
}

/// One rule with a single-item alert and a several-items alert below it.
private func rule(_ cond: String, one: [String: Any], many: [String: Any]) -> [String: Any] {
    ["ActivationRule": cond, "SubInteractions": [
        ["ActivationRule": "sourceItemsCount == 1", "Alert": one],
        ["ActivationRule": "sourceItemsCount > 1", "Alert": many],
    ]]
}

private let name = "firstMatchingItem.filename"
private let count = "matchingItemsCount"
private let share = "firstMatchingItem.userInfo.srn"
private let owner = "firstMatchingItem.userInfo.own"

/// Leaving a Shared folder (or the Account's own shared folder) for anywhere outside it.
private func leaving(_ v: String, _ extra: String = "") -> String {
    "sourceItem.userInfo.v == \"\(v)\" AND sourceItem.userInfo.sr != nil AND sourceItem.userInfo.srt != YES"
        + " AND sourceItem.userInfo.sr != destinationItem.userInfo.sr" + extra
}

private func trashing(_ v: String, _ extra: String = "") -> String {
    "sourceItem.userInfo.v == \"\(v)\" AND sourceItem.userInfo.sr != nil AND sourceItem.userInfo.srt != YES" + extra
}

let interactions: [[String: Any]] = [
    ["ActivationRule": "action == \"Move\"", "SubInteractions": [
        // A: Apple's wording style, one message for every shared folder.
        rule(leaving("A"),
             one: alert("Are you sure you want to move “%@” out of “%@”?", [name, share],
                        "Everyone with access to the shared folder “%@” will lose access to it.", [share], continue: "Move"),
             many: alert("Are you sure you want to move %@ items out of “%@”?", [count, share],
                         "Everyone with access to the shared folder “%@” will lose access to them.", [share], continue: "Move")),
        // B: consequence first, names the owner, and tells apart a folder the Account shares.
        rule(leaving("B", " AND sourceItem.userInfo.out != YES"),
             one: alert("Move “%@” out of %@’s folder?", [name, owner],
                        "It disappears from “%@” for %@ and everyone else in it. In your Cloud Drive it uses your storage.", [share, owner],
                        continue: "Move Anyway"),
             many: alert("Move %@ items out of %@’s folder?", [count, owner],
                         "They disappear from “%@” for %@ and everyone else in it. In your Cloud Drive they use your storage.", [share, owner],
                         continue: "Move Anyway")),
        rule(leaving("B", " AND sourceItem.userInfo.out == YES"),
             one: alert("Stop sharing “%@”?", [name], "People you share “%@” with will no longer see it.", [share], continue: "Move Anyway"),
             many: alert("Stop sharing %@ items?", [count], "People you share “%@” with will no longer see them.", [share],
                         continue: "Move Anyway")),
        // C: short wording, plus a warning when moving an item into someone else's Shared folder.
        rule(leaving("C"),
             one: alert("Take “%@” out of “%@”?", [name, share], "Other people in “%@” will no longer see it.", [share], continue: "Move"),
             many: alert("Take %@ items out of “%@”?", [count, share], "Other people in “%@” will no longer see them.", [share],
                         continue: "Move")),
        rule("sourceItem.userInfo.v == \"C\" AND sourceItem.userInfo.sr == nil AND destinationItem.userInfo.own != nil",
             one: alert("Move “%@” into %@’s folder?", [name, "destinationItem.userInfo.own"],
                        "Everyone in “%@” will see it, and it will count against %@’s storage.",
                        ["destinationItem.userInfo.srn", "destinationItem.userInfo.own"], continue: "Move"),
             many: alert("Move %@ items into %@’s folder?", [count, "destinationItem.userInfo.own"],
                         "Everyone in “%@” will see them, and they will count against %@’s storage.",
                         ["destinationItem.userInfo.srn", "destinationItem.userInfo.own"], continue: "Move")),
    ]],
    ["ActivationRule": "action == \"Trash\"", "SubInteractions": [
        rule(trashing("A"),
             one: alert("Are you sure you want to move “%@” to the Trash?", [name],
                        "It will be removed from the shared folder “%@” for everyone. You can put it back from the Trash.", [share],
                        continue: "Move to Trash"),
             many: alert("Are you sure you want to move %@ items to the Trash?", [count],
                         "They will be removed from the shared folder “%@” for everyone. You can put them back from the Trash.", [share],
                         continue: "Move to Trash")),
        rule(trashing("B", " AND sourceItem.userInfo.out != YES"),
             one: alert("Remove “%@” from %@’s folder?", [name, owner],
                        "It disappears for everyone in “%@”. A copy goes to your Rubbish Bin and uses your storage.", [share],
                        continue: "Move to Trash", destructive: true),
             many: alert("Remove %@ items from %@’s folder?", [count, owner],
                         "They disappear for everyone in “%@”. Copies go to your Rubbish Bin and use your storage.", [share],
                         continue: "Move to Trash", destructive: true)),
        rule(trashing("C"),
             one: alert("Move “%@” to the Trash?", [name], "Other people in “%@” will no longer see it. You can put it back.", [share],
                        continue: "Move to Trash"),
             many: alert("Move %@ items to the Trash?", [count], "Other people in “%@” will no longer see them. You can put them back.",
                         [share], continue: "Move to Trash")),
    ]],
]
