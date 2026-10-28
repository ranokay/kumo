@preconcurrency import FileProvider
import Foundation
import KumoLogic
import os

/// The release build's hooks: Kumo has no debug Drive, so every hook declines
/// and the extension falls back to an empty Drive.
enum DebugDriveHooks {
  static func item(
    for identifier: NSFileProviderItemIdentifier,
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: Logger
  ) -> Result<any NSFileProviderItem, any Error>? {
    nil
  }

  static func contents(
    for identifier: NSFileProviderItemIdentifier,
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: Logger
  ) -> Result<(URL, any NSFileProviderItem), any Error>? {
    nil
  }

  static func enumerator(
    in domain: NSFileProviderDomain,
    variant: Variant?,
    logger: Logger
  ) -> (any NSFileProviderEnumerator)? {
    nil
  }
}
