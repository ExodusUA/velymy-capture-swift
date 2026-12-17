actor CapturePhotoTransferSlots {
  private var available = 2
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func run<T: Sendable>(_ transfer: @Sendable () async throws -> T) async throws -> T {
    if available > 0 { available -= 1 }
    else { await withCheckedContinuation { waiting.append($0) } }
    defer {
      if waiting.isEmpty { available += 1 }
      else { waiting.removeFirst().resume() }
    }
    try Task.checkCancellation()
    return try await transfer()
  }
}
