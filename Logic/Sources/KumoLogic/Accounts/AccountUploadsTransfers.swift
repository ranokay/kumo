import Foundation

/// The uploads the Transfers tab and window show, and the user's Cancel.
extension AccountUploads {
  /// Every upload this Account is running now, in the shape the status model
  /// draws. A transfer the SDK resumed after a restart counts too.
  func transfers() -> [LiveTransfer] {
    var rows: [LiveTransfer] = []
    for (item, run) in running {
      rows.append(
        LiveTransfer(
          account: accountEmail,
          item: item.hex,
          name: run.name,
          direction: .upload,
          transferred: run.lastTransferred,
          total: run.total,
          state: .uploading
        )
      )
    }
    for (item, info) in resumedInfo
    where running[item] == nil && info.running {
      rows.append(
        LiveTransfer(
          account: accountEmail,
          item: item.hex,
          name: info.name,
          direction: .upload,
          transferred: info.transferred,
          total: info.total,
          state: .uploading
        )
      )
    }
    return rows
  }

  /// Cancels the item's upload, as the Transfers window's Cancel does
  /// (ADR-0013): the calls fail with `cancelledByUser`, the SDK stops the
  /// transfer and its bytes are dropped. The staged clone stays for the Drive's
  /// Retry. Returns the run's name and content stamp, or nil when nothing was
  /// running.
  func cancel(item: ItemIdentifier) async -> (name: String, stamp: UploadStamp?)? {
    guard let run = running[item] else { return nil }
    // Fail the calls before the transfer stops, so a finish never answers them.
    if var current = running[item] {
      let waiters = current.waiters
      current.waiters.removeAll()
      current.sinks.removeAll()
      running[item] = current
      resume(waiters, result: .failure(UploadFailure.cancelledByUser))
    }
    if let token = run.token {
      await run.mega.cancelUpload(as: token)
    } else if let path = run.path {
      await run.mega.cancelActiveUpload(at: path)
    }
    if run.isResumed, let path = run.path,
      let resumed = resumedRuns.removeValue(forKey: path.path)
    {
      // The resumed run's task only waits for the SDK's finish event. End it
      // here so its pending work and claim are released even if the event is
      // late or lost.
      _ = await finish(
        run: resumed.id,
        claim: resumed.claim,
        call: resumed.call,
        node: nil,
        error: UploadFailure.cancelledByUser
      )
      resumed.signal.finish()
    } else {
      run.task.cancel()
      _ = await run.task.value
    }
    resumedInfo[item] = nil
    logger?.info("app cancelled an upload", .identifier(item.hex))
    return (run.name, run.stamp)
  }
}
