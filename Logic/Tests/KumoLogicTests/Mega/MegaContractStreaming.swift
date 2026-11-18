import Foundation
import KumoLogic
import Synchronization
import Testing

extension MegaContract {
  /// MEGA-24: `startStreaming` delivers exactly the file's bytes for the range,
  /// in file order, and a range past the end fails instead of answering.
  public static func streamsRanges(_ context: MegaContractContext) async {
    await withMega(context) { mega in
      _ = try await mega.signIn(
        email: context.credentials.email,
        password: context.credentials.password
      )
      try await mega.fetchNodes { _ in
        // The contract needs the tree, not its progress.
      }
      let node = try #require(context.fixture.fileNode)
      let contents = try #require(context.fixture.fileContents[node.handle])
      let size = Int64(contents.count)
      let ranges: [(offset: Int64, length: Int64)] = [
        (0, 16),
        (40, 20),
        (size - 8, 8),
      ]
      for range in ranges {
        let recorder = MegaStreamRecorder()
        try await mega.startStreaming(
          node.handle,
          from: range.offset,
          length: range.length,
          as: MegaStreamToken()
        ) { chunk in
          recorder.record(chunk)
          return true
        }
        #expect(
          recorder.bytes
            == contents.subdata(in: Int(range.offset)..<Int(range.offset + range.length)))
      }

      do {
        try await mega.startStreaming(
          node.handle,
          from: size + 64,
          length: 16,
          as: MegaStreamToken()
        ) { _ in true }
        Issue.record("a range past the file's end was accepted")
      } catch let error as MegaError {
        // The fake answers API_EARGS; the SDK's build answers API_ENOENT for
        // the same request. Kumo clamps to the file so neither reaches a call.
        _ = error
      } catch {
        Issue.record("a range past the end failed with \(error)")
      }
    }
  }
}

/// Collects one streamed read's buffers, checking they arrive in file order.
private final class MegaStreamRecorder: @unchecked Sendable {
  private struct State {
    var collected = Data()
    var nextOffset: Int64?
  }

  private let state = Mutex(State())

  func record(_ chunk: MegaStreamChunk) {
    state.withLock { state in
      if let next = state.nextOffset, chunk.offset != next {
        Issue.record("a buffer arrived at \(chunk.offset) instead of \(next)")
      }
      state.nextOffset = chunk.offset + Int64(chunk.data.count)
      state.collected.append(chunk.data)
    }
  }

  var bytes: Data {
    state.withLock { $0.collected }
  }
}
