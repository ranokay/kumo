import Testing

/// MEASURE-1. Not a gate: the spike's own project runs this one test, and the
/// result is in `docs/research/mega-version-batches.md`.
@Suite("MEASURE-1")
struct VersionBatchesTests {
  @Test func versionHalvesGaps() async throws {
    try await VersionBatches.run()
  }
}
