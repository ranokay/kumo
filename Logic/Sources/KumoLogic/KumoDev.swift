/// Kumo Dev's test Drives. Defined once for the app and the extension, so the
/// two processes can never disagree about which Drive is the debug one.
public enum KumoDev {
  public static let driveIdentifier = "kumo-debug"
  public static let probeDriveIdentifier = "kumo-debug-probe"
  public static let driveDisplayName = "Kumo Dev Debug"
  public static let probeDriveDisplayName = "Kumo Dev Probe"
}
