import Foundation

/// The name the Mac's edited file takes in a conflict (ADR-0005):
/// `Budget (Conflicted copy 2026-10-20 14.32).xlsx`. The date and time are
/// local, the extension stays so the file opens in the same app, and a taken
/// name gets ` 2`, ` 3` inside the parentheses.
public enum ConflictedCopyName {
  public static let marker = "Conflicted copy"

  /// The first free name for a copy of `original`, dated `date`. `isTaken`
  /// answers with the Mac's own name rule for the folder the copy lands in.
  public static func make(
    original: String,
    at date: Date,
    timeZone: TimeZone = .current,
    isTaken: (String) -> Bool
  ) -> String {
    let stamp = timestamp(date, timeZone: timeZone)
    var index = 1
    while true {
      let numbered = index == 1 ? stamp : "\(stamp) \(index)"
      let candidate = name(original: original, stamp: numbered)
      if !isTaken(candidate) {
        return candidate
      }
      index += 1
    }
  }

  /// The name for one stamp value, with the marker inside the parentheses.
  public static func name(original: String, stamp: String) -> String {
    let url = URL(fileURLWithPath: original)
    let suffix = url.pathExtension
    let base = suffix.isEmpty ? original : url.deletingPathExtension().lastPathComponent
    let tagged = "\(base) (\(marker) \(stamp))"
    return suffix.isEmpty ? tagged : "\(tagged).\(suffix)"
  }

  /// `yyyy-MM-dd HH.mm` in the given zone, as the ticket's example shows.
  public static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "yyyy-MM-dd HH.mm"
    return formatter.string(from: date)
  }
}
