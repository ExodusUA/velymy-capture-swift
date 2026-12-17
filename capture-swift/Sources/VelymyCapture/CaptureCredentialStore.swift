import Foundation

private typealias CredentialWaiter = CheckedContinuation<CaptureCredentials, Error>

actor CaptureCredentialStore {
  private let sessionId: UUID
  private let expiresAt: Date
  private let refresh: @Sendable (UUID) async throws -> CaptureCredentials
  private var credentials: CaptureCredentials
  private var isRefreshing = false
  private var waiters: [UUID: CredentialWaiter] = [:]

  init(sessionId: UUID, expiresAt: Date, credentials: CaptureCredentials,
       refresh: @escaping @Sendable (UUID) async throws -> CaptureCredentials) {
    self.sessionId = sessionId
    self.expiresAt = expiresAt
    self.credentials = credentials
    self.refresh = refresh
  }

  func token(replacing rejectedToken: String? = nil) async throws -> String {
    try Task.checkCancellation()
    guard expiresAt > Date() else { throw CaptureError.sessionExpired }
    if !isRefreshing, credentials.tokenExpiresAt > Date(), credentials.sdkToken != rejectedToken {
      return credentials.sdkToken
    }

    let waiterId = UUID()
    let updated = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (waiter: CredentialWaiter) in
        guard !Task.isCancelled else {
          waiter.resume(throwing: CancellationError())
          return
        }
        waiters[waiterId] = waiter
        if !isRefreshing {
          isRefreshing = true
          Task { await refreshOnce(rejectedToken: rejectedToken) }
        }
      }
    } onCancel: {
      Task { await self.cancelWaiter(waiterId) }
    }
    try Task.checkCancellation()
    return updated.sdkToken
  }

  private func refreshOnce(rejectedToken: String?) async {
    let timing = CaptureUploadTiming(sessionId: sessionId, stage: "credentials_refresh")
    let renewed = try? await refresh(sessionId)
    let outcome: Result<CaptureCredentials, Error>
    if expiresAt <= Date() {
      outcome = .failure(CaptureError.sessionExpired)
    } else if let renewed, renewed.matches(sessionId), renewed.tokenExpiresAt > Date(),
              renewed.sdkToken != rejectedToken {
      credentials = renewed
      outcome = .success(renewed)
    } else {
      outcome = .failure(CaptureError.credentialsUnavailable)
    }
    isRefreshing = false
    if case .success = outcome { timing.finish(true) } else { timing.finish(false) }
    let listeners = waiters.values
    waiters.removeAll()
    for listener in listeners { listener.resume(with: outcome) }
  }

  private func cancelWaiter(_ id: UUID) {
    // Rotation may already have reached the backend. Keep its result for later callers.
    waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
  }
}
