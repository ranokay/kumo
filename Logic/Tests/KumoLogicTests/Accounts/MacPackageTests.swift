import Testing

@testable import KumoLogic

/// ADR-0005's package rule: a folder whose extension conforms to
/// `com.apple.package`, which is what a conflict inside one resolves at.
@Suite("Packages")
struct MacPackageTests {
  @Test("a TextEdit .rtfd folder and a Pages document are packages")
  func documentsArePackages() {
    #expect(MacPackage.isPackage(name: "Notes.rtfd"))
    #expect(MacPackage.isPackage(name: "Report.pages"))
    #expect(MacPackage.isPackage(name: "Budget.numbers"))
  }

  @Test("a plain folder, a file and a name without an extension are not packages")
  func ordinaryNamesAreNotPackages() {
    #expect(!MacPackage.isPackage(name: "Documents"))
    #expect(!MacPackage.isPackage(name: "budget.csv"))
    #expect(!MacPackage.isPackage(name: "notes.txt"))
    #expect(!MacPackage.isPackage(name: "README"))
  }

  @Test("a package name keeps its package kind whatever the case of the extension")
  func theExtensionIsCaseInsensitive() {
    #expect(MacPackage.isPackage(name: "Notes.RTFD"))
  }
}
