@preconcurrency import FileProvider
import Foundation
import KumoLogic

enum ExtensionPageError: Error {
  case malformedToken
  case missingRow(ItemIdentifier)
}

/// A File Provider page is at most 500 bytes. The token is the item
/// identifier, a NUL, then the sort key; a name too long to fit is left out and
/// looked up again on the next call.
enum ExtensionPageToken {
  static func encode(_ token: ItemPageToken) -> Data {
    var data = Data(token.identifier.hex.utf8)
    data.append(0)
    let name = Data(token.name.utf8)
    if data.count + name.count <= 480 {
      data.append(name)
    }
    return data
  }

  static func decode(
    _ page: NSFileProviderPage,
    reader: ItemStoreReader
  ) throws -> ItemPageToken? {
    let data = page.rawValue
    if data == NSFileProviderPage.initialPageSortedByName as Data
      || data == NSFileProviderPage.initialPageSortedByDate as Data
    {
      return nil
    }
    guard data.count >= 16,
      let hex = String(bytes: data.prefix(16), encoding: .utf8),
      let identifier = ItemIdentifier(hex: hex)
    else {
      throw ExtensionPageError.malformedToken
    }

    let name = data.count > 17 ? String(bytes: data.dropFirst(17), encoding: .utf8) ?? "" : ""
    if !name.isEmpty {
      return ItemPageToken(name: name, identifier: identifier)
    }
    guard let row = try reader.item(identifier) else {
      throw ExtensionPageError.missingRow(identifier)
    }
    return ItemPageToken(name: row.name, identifier: identifier)
  }
}
