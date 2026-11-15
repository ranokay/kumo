import Testing

@testable import KumoLogic

/// The pairing a copied tree needs to keep the originals' identifiers
/// (ADR-0003, #82, CONF-9).
@Suite("Tree pairing")
struct TreePairingTests {
  private func item(
    _ path: String,
    kind: MegaNodeKind = .file,
    fingerprint: String? = nil
  ) -> TreePairing.Item {
    TreePairing.Item(
      path: path.split(separator: "/").map(String.init),
      kind: kind,
      fingerprint: fingerprint
    )
  }

  @Test("a copied tree pairs with the original by relative path")
  func pathsPair() {
    let source = [
      item("Attachments", kind: .folder),
      item("Attachments/note.txt", fingerprint: "a"),
      item("TXT.rtf", fingerprint: "b"),
    ]
    let destination = [
      item("TXT.rtf", fingerprint: "b"),
      item("Attachments", kind: .folder),
      item("Attachments/note.txt", fingerprint: "a"),
    ]
    #expect(TreePairing.pairs(source: source, destination: destination) == [2, 0, 1])
  }

  @Test("the fingerprint tells two files the Mac calls the same name apart")
  func theFingerprintBreaksANameTie() {
    let source = [
      item("Photo.png", fingerprint: "first"),
      item("photo.png", fingerprint: "second"),
    ]
    let destination = [
      item("photo.png", fingerprint: "second"),
      item("Photo.png", fingerprint: "first"),
    ]
    #expect(TreePairing.pairs(source: source, destination: destination) == [1, 0])
  }

  @Test("a file under a name the source does not hold has no pair")
  func anUnpairedItemIsNew() {
    let source = [item("TXT.rtf", fingerprint: "a")]
    let destination = [
      item("TXT.rtf", fingerprint: "a"),
      item("Attachments", kind: .folder),
    ]
    #expect(TreePairing.pairs(source: source, destination: destination) == [0, nil])
  }

  @Test("a save that changed the bytes still pairs by its path")
  func aChangedFilePairs() {
    let source = [item("TXT.rtf", fingerprint: "before")]
    let destination = [item("TXT.rtf", fingerprint: "after")]
    #expect(TreePairing.pairs(source: source, destination: destination) == [0])
  }

  @Test("a file and a folder of one name are different items")
  func theKindTakesPart() {
    let source = [item("Notes", kind: .folder)]
    let destination = [item("Notes")]
    #expect(TreePairing.pairs(source: source, destination: destination) == [nil])
  }
}
