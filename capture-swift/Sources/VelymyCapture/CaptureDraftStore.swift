import CryptoKit
import Foundation

/// Optional on-device recovery scoped to a stable partner account and tenant identifier.
public struct CaptureDraftStore: Sendable {
  private let owner: String

  public init(ownerKey: String) throws {
    guard !ownerKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw CaptureError.invalidConfiguration
    }
    owner = SHA256.hash(data: Data(ownerKey.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Returns inactive drafts for this account. The partner must reauthorize a session before opening it.
  public func pendingDrafts() async throws -> [CapturePendingDraft] {
    try await CaptureDraftDisk.shared.pending(owner: owner)
  }

  public func discard(sessionId: UUID, environmentId: UUID) async throws {
    try await CaptureDraftDisk.shared.discard(scope: CaptureDraftScope(owner: owner, environmentId: environmentId, sessionId: sessionId))
  }

  /// Deletes this account's drafts after their capture presentations have closed.
  public func discardAll() async throws {
    try await CaptureDraftDisk.shared.discardAll(owner: owner)
  }

  func acquire(for session: CaptureSession) async throws -> CaptureDraftLease {
    try await CaptureDraftDisk.shared.acquire(scope: CaptureDraftScope(owner: owner, environmentId: session.environmentId,
                                                                       sessionId: session.id))
  }

  func acquire(for draft: CapturePendingDraft) async throws -> CaptureDraftLease {
    try await CaptureDraftDisk.shared.acquire(scope: CaptureDraftScope(owner: owner, environmentId: draft.environmentId,
                                                                       sessionId: draft.sessionId))
  }

  func completedTasks() async throws -> [CaptureTaskHistory] {
    try await CaptureDraftDisk.shared.completed(owner: owner)
  }
}

struct CaptureDraftScope: Hashable, Sendable {
  let owner: String
  let environmentId: UUID
  let sessionId: UUID
}

struct CaptureDraftLease: Sendable {
  let scope: CaptureDraftScope
  let id: UUID
}
