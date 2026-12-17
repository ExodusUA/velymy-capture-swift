import Combine
import Foundation
import UIKit

struct NativeCaptureTask: Identifiable {
  enum State {
    case pending, uploading(CaptureUploadProgress?), waiting(Date), recognizing(CaptureRecognition?)
    case completed(CaptureRecognition), failed(retry: Bool)
  }

  let id: UUID
  let environmentId: UUID
  let date: Date
  var state: State
  var submission: CaptureSubmission? = nil
  var failure: CaptureError? = nil

  var isActive: Bool {
    switch state {
    case .pending, .uploading, .waiting, .recognizing: return true
    default: return false
    }
  }
}

/// Retain one queue per partner account. Camera presentations can be opened and closed independently.
@MainActor
public final class CaptureTaskQueue: ObservableObject {
  @Published private(set) var tasks: [NativeCaptureTask] = []
  let store: CaptureDraftStore
  private let resume: @Sendable (CapturePendingDraft) async throws -> CaptureClient
  private let getResultMedia: (@Sendable (UUID, UUID) async throws -> URL)?
  private var drafts: [UUID: CapturePendingDraft] = [:]
  private var clients: [UUID: CaptureClient] = [:]
  private var upload: Task<Void, Never>?
  private var polls: [UUID: Task<Void, Never>] = [:]
  private var timer: Task<Void, Never>?
  private var restoring: Task<Void, Never>?
  private var active = false
  private var visibility: AnyCancellable?

  public init(store: CaptureDraftStore, getResultMedia: (@Sendable (UUID, UUID) async throws -> URL)? = nil,
              resume: @escaping @Sendable (CapturePendingDraft) async throws -> CaptureClient) {
    self.store = store
    self.resume = resume
    self.getResultMedia = getResultMedia
  }

  public func start() {
    active = UIApplication.shared.applicationState != .background
    if visibility == nil {
      visibility = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
        .map { _ in false }
        .merge(with: NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).map { _ in true })
        .sink { [weak self] foreground in
          Task { @MainActor in
            if foreground { self?.start() }
            else { self?.pause() }
          }
        }
    }
    guard restoring == nil else { return }
    restoring = Task { [weak self] in
      guard let self else { return }
      defer { restoring = nil; pump() }
      for entry in (try? await store.completedTasks()) ?? [] where active {
        remember(entry.result, environmentId: entry.environmentId)
      }
      for draft in (try? await store.pendingDrafts()) ?? [] where active && draft.isApproved {
        guard !tasks.contains(where: { $0.id == draft.sessionId }) else { continue }
        insert(draft, client: nil, date: draft.createdAt ?? Date())
      }
    }
  }

  public func stop() {
    visibility?.cancel()
    visibility = nil
    restoring?.cancel()
    pause()
  }

  private func pause() {
    active = false
    timer?.cancel()
    timer = nil
    upload?.cancel()
    polls.values.forEach { $0.cancel() }
  }

  func add(_ draft: CapturePendingDraft, client: CaptureClient) {
    insert(draft, client: client, date: draft.createdAt ?? Date())
    pump()
  }

  func remember(_ result: CaptureRecognition, environmentId: UUID, client: CaptureClient? = nil) {
    if let client { clients[result.id] = client }
    drafts.removeValue(forKey: result.id)
    if let index = tasks.firstIndex(where: { $0.id == result.id }) { tasks[index].state = .completed(result) }
    else {
      tasks.append(NativeCaptureTask(id: result.id, environmentId: environmentId, date: result.createdAt, state: .completed(result)))
      tasks.sort { $0.date > $1.date }
    }
  }

  func thumbnail(for task: NativeCaptureTask, mediaId: UUID) async -> URL? {
    if let client = clients[task.id], let url = try? await client.getMedia(mediaId).readUrl { return url }
    return try? await getResultMedia?(task.id, mediaId)
  }

  func retry(_ id: UUID) {
    guard let task = tasks.first(where: { $0.id == id }), case .failed(true) = task.state,
          let draft = drafts[id] else { return }
    update(id, draft.recognitionId == nil ? .pending : .recognizing(nil))
    pump()
  }

  func discard(_ task: NativeCaptureTask) async throws {
    guard !task.isActive, polls[task.id] == nil else { return }
    try await store.discard(sessionId: task.id, environmentId: task.environmentId)
    tasks.removeAll { $0.id == task.id }
    drafts.removeValue(forKey: task.id)
    clients.removeValue(forKey: task.id)
  }

  private func insert(_ draft: CapturePendingDraft, client: CaptureClient?, date: Date) {
    drafts[draft.sessionId] = draft
    if let client { clients[draft.sessionId] = client }
    guard !tasks.contains(where: { $0.id == draft.sessionId }) else { return }
    tasks.append(NativeCaptureTask(id: draft.sessionId, environmentId: draft.environmentId, date: date,
                                   state: draft.recognitionId == nil ? .pending : .recognizing(nil)))
    tasks.sort { $0.date > $1.date }
  }

  private func update(_ id: UUID, _ state: NativeCaptureTask.State, submission: CaptureSubmission? = nil, failure: CaptureError? = nil) {
    guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
    var task = tasks[index]
    task.state = state
    task.submission = submission ?? task.submission
    task.failure = failure
    tasks[index] = task
  }

  private func pump() {
    guard active else { return }
    let now = Date()
    var nextWake: Date?
    for task in tasks.reversed() {
      guard let draft = drafts[task.id] else { continue }
      switch task.state {
      case .recognizing where polls[task.id] == nil:
        polls[task.id] = Task { [weak self] in await self?.poll(draft) }
      case .pending where upload == nil:
        beginUpload(draft)
      case .waiting(let date) where upload == nil:
        if date <= now { beginUpload(draft) }
        else { nextWake = min(nextWake ?? date, date) }
      default: break
      }
    }
    if let nextWake, upload == nil, timer == nil {
      timer = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(max(0, nextWake.timeIntervalSinceNow))) }
        catch { return }
        self?.timer = nil
        self?.pump()
      }
    }
  }

  private func beginUpload(_ draft: CapturePendingDraft) {
    update(draft.sessionId, .uploading(nil))
    upload = Task { [weak self] in await self?.submit(draft) }
  }

  private func client(for draft: CapturePendingDraft) async throws -> CaptureClient {
    if let cached = clients[draft.sessionId] { return cached }
    let client = try await resume(draft)
    try Task.checkCancellation()
    clients[draft.sessionId] = client
    return client
  }

  private func submit(_ draft: CapturePendingDraft) async {
    let id = draft.sessionId
    defer { upload = nil; pump() }
    do {
      let lease = try await store.acquire(for: draft)
      do {
        let client = try await client(for: draft)
        let remote = try await client.getSession()
        let submission: CaptureSubmission?
        if remote.recognitionId == nil || remote.uploadState == .uploading {
          guard let saved = try await CaptureDraftDisk.shared.restore(lease), saved.isApproved else {
            throw CaptureError.localDraftUnavailable
          }
          submission = try await client.submitCapture(saved.media) { [weak self] progress in
            Task { @MainActor in
              guard let self, let task = self.tasks.first(where: { $0.id == id }), case .uploading = task.state else { return }
              self.update(id, .uploading(progress))
            }
          }
        } else { submission = nil }
        let receipt = CaptureDraftReceipt(sessionId: id, environmentId: draft.environmentId,
                                          expiresAt: draft.expiresAt, mode: draft.mode, recognitionId: id,
                                          createdAt: draft.createdAt)
        try await CaptureDraftDisk.shared.markAccepted(receipt, lease: lease)
        await CaptureDraftDisk.shared.release(lease)
        drafts[id] = receipt.summary
        update(id, .recognizing(nil), submission: submission)
      } catch {
        await CaptureDraftDisk.shared.release(lease)
        throw error
      }
    } catch is CancellationError {
      update(id, .pending)
    } catch CaptureError.api("CONCURRENCY_LIMIT", _, _, let delay) {
      let wake = min(Date().addingTimeInterval(max(1, delay ?? 5)), draft.expiresAt)
      if wake > Date() { update(id, .waiting(wake)) }
      else { update(id, .failed(retry: false), failure: .sessionExpired) }
    } catch {
      fail(id, error)
    }
  }

  private func poll(_ draft: CapturePendingDraft) async {
    let id = draft.sessionId
    defer { polls[id] = nil; pump() }
    do {
      let client = try await client(for: draft)
      let result = try await client.waitForResult { [weak self] recognition in
        Task { @MainActor in
          guard let self, let task = self.tasks.first(where: { $0.id == id }), case .recognizing(let prior) = task.state,
                (prior?.version ?? 0) <= recognition.version else { return }
          self.update(id, .recognizing(recognition))
        }
      }
      let lease = try await store.acquire(for: draft)
      do {
        try await CaptureDraftDisk.shared.saveCompleted(result, lease: lease)
        await CaptureDraftDisk.shared.release(lease)
      } catch {
        await CaptureDraftDisk.shared.release(lease)
        throw error
      }
      remember(result, environmentId: draft.environmentId, client: client)
    } catch is CancellationError {
      // The retained receipt can be observed again when the queue resumes.
    } catch {
      fail(id, error)
    }
  }

  private func fail(_ id: UUID, _ error: Error) {
    let capture = error as? CaptureError
    let canRetry = capture == nil || capture?.recovery == .retry || capture?.recovery == .refreshCredentials ||
      capture?.recovery == .refreshUploadURL
    update(id, .failed(retry: canRetry), failure: capture)
  }
}
