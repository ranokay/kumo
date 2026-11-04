import Foundation
import KumoLogic
import Testing

/// ADR-0019's upload scenarios: a new file and a new Version carry both images,
/// every kind the format lists claim reaches the processor, and a file uploaded
/// from outside the upload staging folder gets none.
@Suite("SDK graphics processor", .serialized)
struct GfxSDKTests {
  @Test("GFX-4: a new file and a new Version upload with both images")
  func newFileAndVersionCarryBothImages() async throws {
    try await withGfxRun { run in
      let wasOn = try await run.mega.fileVersioning()
      if !wasOn { try await run.mega.setFileVersioning(true) }
      do {
        let first = try await run.upload("photo.jpg")
        try await expectBothImages(run, of: first)

        // The same cloud name with new content is a new Version.
        let second = try await run.upload("photo.jpg")
        #expect(second.handle != first.handle, "the second upload kept the first handle")
        try await expectBothImages(run, of: second)
        let old = try await run.mega.node(first.handle)
        #expect(old.parent == second.handle, "MEGA did not keep the earlier Version")
        print("GFX-4: \(first.handle.hex) then \(second.handle.hex), both with both images")
      } catch {
        if !wasOn { try? await run.mega.setFileVersioning(wasOn) }
        throw error
      }
      if !wasOn { try await run.mega.setFileVersioning(wasOn) }
    }
  }

  @Test("GFX-5: a file outside the staging folder gets no images, and downloading it adds none")
  func outsideStagingGetsNoImages() async throws {
    try await withGfxRun { run in
      let outside = run.directory.url.appendingPathComponent("Outside", isDirectory: true)
      try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
      var contents = try Data(contentsOf: TestSamples.url("photo.jpg"))
      contents.append(TestSamples.randomBytes(count: 16))
      let clone = outside.appendingPathComponent(TestSamples.cloneName())
      try contents.write(to: clone)

      let node = try await run.mega.uploadFile(
        at: clone, named: "outside.jpg", in: run.run.handle)
      try await expectNoImages(run, of: node)

      // The local name carries .jpg, so the SDK's download fill-in really asks
      // the processor about the download path (src/transfer.cpp:1269-1290).
      let destination = run.directory.url.appendingPathComponent("Downloads/outside.jpg")
      try FileManager.default.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try await run.mega.download(
        node.handle, as: MegaDownloadToken(), to: destination
      ) { _ in }

      // The note measured the fill-in at 0.5 to 1.3 s after the download.
      try await Task.sleep(for: .seconds(5))
      try await expectNoImages(run, of: node)
      try await Task.sleep(for: .seconds(5))
      try await expectNoImages(run, of: node)
      print("GFX-5: \(node.name) stayed without images 10 s after its download")
    }
  }

  @Test("GFX-6: photo, RAW, video and PDF get both images; a text file gets none")
  func everyListedKindGetsBothImages() async throws {
    try await withGfxRun { run in
      for sample in ["photo.jpg", "raw.nef", "clip.mp4", "page.pdf"] {
        let node = try await run.upload(sample)
        try await expectBothImages(run, of: node)
        print("GFX-6: \(sample) got both images")
      }

      // The list keeps these away from the processor entirely.
      let text = try await run.upload("notes.txt")
      try await expectNoImages(run, of: text)

      // A listed kind the processor can't read uploads with neither image.
      let broken = try await run.upload(contents: Data("not an image".utf8), as: "broken.jpg")
      try await expectNoImages(run, of: broken)

      // The SDK lowercases the extension before it matches the list
      // (src/utils.cpp:4066-4091), and the content type lookup does too.
      let upper = try await run.upload("photo.jpg", as: "IMG_0001.JPG")
      try await expectBothImages(run, of: upper)
      let rawUpper = try await run.upload("raw.nef", as: "_MG_1.NEF")
      try await expectBothImages(run, of: rawUpper)
      print(
        "GFX-6: notes.txt and broken.jpg have neither image; IMG_0001.JPG and _MG_1.NEF have both")
    }
  }
}
