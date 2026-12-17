@preconcurrency import AVFoundation
import Combine
import Foundation
#if canImport(VelymyCaptureCameraCore)
import VelymyCaptureCameraCore
#endif

public enum CaptureReturnWhen: String, Sendable {
  case submitted, completed
}

public enum CaptureViewOutcome: Sendable {
  case submitted(CaptureSubmission)
  case completed(CaptureRecognition)
  case cancelled(recognitionId: UUID?)
}

@MainActor
final class NativeCaptureFlow: ObservableObject {
  enum Phase {
    case connecting, loading, camera, recording(Date), saving, review
    case uploading(CaptureUploadProgress?), recognizing(CaptureRecognition?)
    case queued(UUID), submitted(CaptureSubmission), result(CaptureRecognition), failure(Failure), ending
  }

  enum Step { case prepare, save, retake, upload, recognition, enqueue, next }

  struct Failure {
    let message: String
    let retry: Step?
    var settings = false
    var overCamera = false
  }

  @Published private(set) var phase = Phase.connecting {
    didSet {
      switch phase {
      case .queued: break
      default: if queuedTask != nil { queuedTask = nil }
      }
      publishProgress()
    }
  }
  @Published private(set) var queuedTask: NativeCaptureTask?
  @Published private(set) var camera: NativeCaptureCamera?
  @Published private(set) var controls: CaptureCameraControlState?
  @Published private(set) var subject = CaptureSubject()
  @Published private(set) var controlsBusy = false
  @Published private var requestedTorch: AVCaptureDevice.TorchMode?
  @Published private(set) var media: CaptureMedia?
  @Published var importErrorMessage: String?

  let mode: CaptureInputMode
  private var client: CaptureClient
  private let returnWhen: CaptureReturnWhen
  private let autoClose: Bool
  private let language: CaptureLanguage?
  var localization: CaptureLocalization {
    CaptureLocalization(language: language ?? CaptureLanguage(rawValue: (captureSession ?? client.initialSession).options.locale))
  }
  private let draftStore: CaptureDraftStore?
  let taskQueue: CaptureTaskQueue?
  private let newSession: (@Sendable (UUID) async throws -> CaptureClient)?
  private let onFinished: @MainActor (CaptureViewOutcome) -> Void
  private let onEvent: (@MainActor (CaptureViewEvent) -> Void)?
  private var emittedSubmission: UUID?
  private var emittedResult: UUID?
  private var queueFailureReported = false
  private var lastProgress: CaptureViewEvent?
  private var queueObservation: AnyCancellable?
  private var operation: Task<Void, Never>?
  private var controlOperation: Task<Void, Never>?
  private var cameraGeneration = 0
  private var recognitionId: UUID?
  private var captureSession: CaptureSession?
  private var draftLease: CaptureDraftLease?
  private var isDraftSaved = false
  private var nextAttemptId: UUID?
  private var closing = false

  init(client: CaptureClient, mode: CaptureInputMode, returnWhen: CaptureReturnWhen, autoClose: Bool, draftStore: CaptureDraftStore?,
       taskQueue: CaptureTaskQueue?, newSession: (@Sendable (UUID) async throws -> CaptureClient)?,
       language: CaptureLanguage? = nil, onEvent: (@MainActor (CaptureViewEvent) -> Void)?,
       onFinished: @escaping @MainActor (CaptureViewOutcome) -> Void) {
    self.client = client
    self.mode = mode
    self.returnWhen = returnWhen
    self.autoClose = autoClose
    self.language = language
    self.draftStore = taskQueue?.store ?? draftStore
    self.taskQueue = taskQueue
    self.newSession = newSession
    self.onFinished = onFinished
    self.onEvent = onEvent
  }

  var isCameraReady: Bool {
    if case .camera = phase { return !controlsBusy }
    return false
  }

  var canRecordNext: Bool { taskQueue != nil && newSession != nil }
  var canChooseVideo: Bool { captureSession?.capabilities.inputModes.contains(.videoOnly) == true }
  var maximumDuration: Int {
    let localLimit = CaptureCameraProfile.maximumDurationSeconds
    return min(captureSession?.capabilities.maxVideoDurationSeconds ?? localLimit, localLimit)
  }
  var maxProductsPerRecognition: Int? {
    guard let captureSession, captureSession.options.recognitionMode != "single_product" else { return nil }
    return captureSession.capabilities.maxProductsPerRecognition
  }

  var shouldConfirmExit: Bool {
    switch phase {
    case .recording, .saving, .review, .uploading, .recognizing, .queued: return true
    case .failure: return media != nil || recognitionId != nil
    default: return false
    }
  }

  var exitMessage: String {
    if case .queued = phase { return "capture.tasks.background" }
    if recognitionId != nil { return "capture.leave.submitted" }
    return isDraftSaved ? "capture.leave.saved" : "capture.leave.media"
  }

  func open() {
    guard case .connecting = phase, operation == nil else { return }
    queueObservation = taskQueue?.$tasks.sink { [weak self] tasks in self?.observeQueuedTasks(tasks) }
    launch(.prepare)
  }

  func record() {
    guard isCameraReady, let camera, operation == nil else { return }
    let preuploads = captureSession?.capabilities.canPreuploadPhotos == true ? NativeCapturePhotoPreuploads(client: client) : nil
    phase = .recording(Date())
    operation = Task {
      defer { preuploads?.stop(); operation = nil }
      do {
        let captured = try await camera.record(onPhotoSaved: { preuploads?.enqueue($0) }) {
          if case .recording = phase { phase = .saving }
        }
        preuploads?.stop()
        await releaseCamera()
        if closing || Task.isCancelled {
          captured.removeLocalFiles()
          return
        }
        media = captured
        try await saveReview()
      } catch {
        await releaseCamera()
        if !closing { reportError(error, step: media == nil ? .prepare : .save) }
      }
    }
  }

  func stop() {
    guard case .recording = phase else { return }
    phase = .saving
    camera?.stopRecording()
  }

  func retake() {
    guard case .review = phase else { return }
    launch(.retake)
  }

  func importVideo(_ load: @escaping @Sendable () async throws -> CapturePickedVideo?) {
    guard isCameraReady, canChooseVideo, operation == nil else { return }
    phase = .saving
    operation = Task {
      defer { operation = nil }
      do {
        guard let picked = try await load() else { throw CapturePickedVideo.ImportError.invalidVideo }
        guard case .file(let url) = picked else { throw CapturePickedVideo.ImportError.tooLarge }
        defer { CaptureMedia.removeFile(at: url) }
        try Task.checkCancellation()
        let destination: URL
        if let draftLease { destination = try await CaptureDraftDisk.shared.workingDirectory(draftLease) }
        else { destination = FileManager.default.temporaryDirectory }
        let copied = try await CapturePickedVideo.media(from: url, in: destination, maxDuration: maximumDuration)
        if closing || Task.isCancelled { copied.removeLocalFiles(); return }
        await releaseCamera()
        if closing || Task.isCancelled { copied.removeLocalFiles(); return }
        media = copied
        try await saveReview()
      } catch {
        guard !closing, !Task.isCancelled else { return }
        if camera != nil {
          phase = .camera
          switch error {
          case CapturePickedVideo.ImportError.tooLarge:
            importErrorMessage = localization("capture.error.importTooLarge")
          case CapturePickedVideo.ImportError.tooLong:
            importErrorMessage = localization.format("capture.error.importTooLong", maximumDuration)
          default:
            importErrorMessage = localization("capture.error.import")
          }
        } else {
          reportError(error, step: .save)
        }
      }
    }
  }

  func confirm() {
    guard case .review = phase else { return }
    logApproval()
    launch(taskQueue != nil && returnWhen == .completed ? .enqueue : .upload)
  }

  func recordNext() {
    guard canRecordNext else { return }
    switch phase {
    case .review:
      logApproval()
      launch(.next)
    case .queued: launch(.next)
    default: break
    }
  }

  private func logApproval() {
    guard let sessionId = captureSession?.id else { return }
    CaptureUploadTiming(sessionId: sessionId, stage: "capture_approved", photoCount: media?.photos.count).finish(true)
  }

  private func observeQueuedTasks(_ tasks: [NativeCaptureTask]) {
    guard case .queued(let id) = phase, !closing, let task = tasks.first(where: { $0.id == id }) else { return }
    queuedTask = task
    if let submission = task.submission { reportSubmission(submission) }
    switch task.state {
    case .completed(let result):
      reportResult(result)
      if !autoClose { phase = .result(result) }
      else { openTaskResult(result) }
    case .uploading(let progress):
      emitProgress(.uploading, upload: progress)
    case .recognizing(let update):
      if let update { reportSubmission(CaptureSubmission(recognitionId: update.id, status: update.status)) }
      emitProgress(.recognizing, update: update)
    case .failed(let retry):
      if !queueFailureReported {
        queueFailureReported = true
        onEvent?(.init(.error, sessionId: id, recognitionId: recognitionId, stage: progressStage,
                       code: task.failure?.eventCode ?? "UNKNOWN_ERROR", recovery: retry ? .retry : CaptureRecovery.none))
      }
      return
    case .pending, .waiting:
      emitProgress(.queued)
    }
    queueFailureReported = false
  }

  func resultMedia(_ id: UUID) async -> URL? {
    try? await client.getMedia(id).readUrl
  }

  func openTaskResult(_ result: CaptureRecognition) {
    guard !closing else { return }
    reportResult(result, includeSubmission: result.id == client.initialSession.id)
    closing = true
    phase = .ending
    operation?.cancel()
    controlOperation?.cancel()
    let operation = self.operation
    let control = controlOperation
    Task {
      await releaseCamera()
      await control?.value
      await operation?.value
      if draftLease == nil { media?.removeLocalFiles() }
      await releaseDraft()
      onFinished(.completed(result))
    }
  }

  func retry() {
    if case .queued(let id) = phase, case .failed(true) = queuedTask?.state {
      taskQueue?.retry(id)
      return
    }
    guard case .failure(let failure) = phase, let step = failure.retry else { return }
    launch(step)
  }

  var torchMode: AVCaptureDevice.TorchMode {
    requestedTorch ?? confirmedTorchMode
  }

  private var confirmedTorchMode: AVCaptureDevice.TorchMode {
    controls?.torchAuto == true ? .auto : controls?.torch == true ? .on : .off
  }

  var canChangeTorch: Bool {
    guard case .camera = phase, !closing, controls?.torchAvailable == true else { return false }
    return !controlsBusy || requestedTorch != nil
  }

  func changeTorch(_ mode: AVCaptureDevice.TorchMode) {
    guard canChangeTorch, let camera, mode != torchMode else { return }
    requestedTorch = mode
    // A single writer applies the latest tap after the in-flight device command.
    guard !controlsBusy else { return }
    let generation = cameraGeneration
    controlsBusy = true
    controlOperation = Task {
      defer {
        if generation == cameraGeneration {
          requestedTorch = nil
          controlsBusy = false
          controlOperation = nil
        }
      }
      while !Task.isCancelled, !closing, generation == cameraGeneration, case .camera = phase,
            let target = requestedTorch, target != confirmedTorchMode {
        do {
          let updated = try await camera.setTorch(target)
          guard generation == cameraGeneration, !closing else { return }
          controls = updated
        } catch {
          // Keep the last confirmed mode and the live preview on a rejected request.
          if requestedTorch == target { return }
        }
        if requestedTorch == target { return }
      }
    }
  }

  func changeZoom(reset: Bool) {
    guard let controls else { return }
    changeControls { try await $0.setZoom(reset ? 0 : min(0.5, controls.zoom + 0.1)) }
  }

  func flipCamera() {
    guard let controls else { return }
    changeControls { try await $0.selectCamera(controls.facing == .back ? .front : .back) }
  }

  func close(notify: Bool) {
    guard !closing else { return }
    if notify, case .submitted(let submission) = phase {
      Task { await finish(.submitted(submission)) }
      return
    }
    if notify, case .result(let result) = phase {
      completeResult(result)
      return
    }
    closing = true
    phase = .ending
    operation?.cancel()
    controlOperation?.cancel()
    let pending = operation
    let pendingControl = controlOperation
    Task {
      await releaseCamera()
      await pendingControl?.value
      await pending?.value
      if draftLease == nil { media?.removeLocalFiles() }
      media = nil
      await releaseDraft()
      if notify {
        let submittedId = await client.submittedRecognitionId
        let id = recognitionId ?? submittedId
        onEvent?(.init(.cancelled, sessionId: client.initialSession.id, recognitionId: id, reason: "user_closed"))
        onFinished(.cancelled(recognitionId: id))
      }
    }
  }

  private func launch(_ step: Step) {
    guard !closing, operation == nil else { return }
    switch step {
    case .prepare, .retake, .next: phase = .connecting
    case .save: phase = .saving
    case .upload, .enqueue: phase = .uploading(nil)
    case .recognition: phase = .recognizing(nil)
    }
    operation = Task {
      defer { operation = nil }
      var retryStep = step
      do {
        switch step {
        case .prepare, .retake:
          if step == .retake {
            if let draftLease { try await CaptureDraftDisk.shared.retake(draftLease) }
            else { media?.removeLocalFiles() }
            media = nil
            isDraftSaved = false
            retryStep = .prepare
          }
          let state = try await checkSession(using: client)
          try Task.checkCancellation()
          captureSession = state.session
          if draftLease == nil, let draftStore { draftLease = try await draftStore.acquire(for: state.session) }
          try Task.checkCancellation()
          if state.recognitionId == nil || state.uploadState == .uploading,
             let draftLease, let draft = try await CaptureDraftDisk.shared.restore(draftLease) {
            try Task.checkCancellation()
            media = draft.media
            isDraftSaved = true
            if draft.isApproved {
              retryStep = .upload
              phase = .uploading(nil)
              try await submitReadyMedia()
            } else {
              try requireFreshSession(state)
              try draft.media.validate(against: state.session.capabilities)
              phase = .review
            }
          } else if let recognitionId = state.recognitionId {
            self.recognitionId = recognitionId
            await recordAcceptedMedia()
            retryStep = .recognition
            try await observeRecognition()
          } else {
            try await prepareCamera(for: state)
          }
        case .save:
          try await saveReview()
        case .upload:
          try await submitReadyMedia()
        case .recognition:
          try await observeRecognition()
        case .enqueue:
          phase = .queued(try await handOff())
          observeQueuedTasks(taskQueue?.tasks ?? [])
        case .next:
          try await startNextCapture()
        }
      } catch {
        if retryStep == .prepare { await releaseCamera() }
        if !closing {
          reportError(error, step: recognitionId == nil ? retryStep : .recognition)
        }
      }
    }
  }

  private func startNextCapture() async throws {
    guard let newSession else { throw CaptureError.invalidConfiguration }
    if media != nil { _ = try await handOff() }
    recognitionId = nil
    let id = nextAttemptId ?? UUID()
    nextAttemptId = id
    let next = try await newSession(id)
    try Task.checkCancellation()
    let state = try await checkSession(using: next)
    try Task.checkCancellation()
    client = next
    captureSession = state.session
    if let draftStore { draftLease = try await draftStore.acquire(for: state.session) }
    do {
      try await prepareCamera(for: state)
      nextAttemptId = nil
    } catch {
      await releaseCamera()
      await releaseDraft()
      throw error
    }
  }

  private func handOff() async throws -> UUID {
    guard let taskQueue, let draftLease else { throw CaptureError.localDraftUnavailable }
    try await CaptureDraftDisk.shared.approve(draftLease)
    let draft = try await CaptureDraftDisk.shared.approvedDraft(draftLease)
    await releaseDraft()
    taskQueue.add(draft, client: client)
    queueFailureReported = false
    media = nil
    captureSession = nil
    isDraftSaved = false
    return draft.sessionId
  }

  private func checkSession(using client: CaptureClient) async throws -> CaptureSessionState {
    try await withThrowingTaskGroup(of: CaptureSessionState.self) { group in
      group.addTask { try await client.getSession() }
      group.addTask {
        try await Task.sleep(for: .seconds(12))
        throw CaptureError.network
      }
      defer { group.cancelAll() }
      guard let state = try await group.next() else { throw CancellationError() }
      return state
    }
  }

  private func prepareCamera(for state: CaptureSessionState) async throws {
    await releaseCamera()
    try Task.checkCancellation()
    try requireFreshSession(state)
    let caps = state.session.capabilities
    guard caps.inputModes.contains(mode), mode == .videoOnly || caps.maxPhotos > 0 else { throw CaptureError.invalidConfiguration }
    let destination: URL?
    if let draftLease { destination = try await CaptureDraftDisk.shared.workingDirectory(draftLease) }
    else { destination = nil }
    try Task.checkCancellation()

    phase = .loading
    cameraGeneration += 1
    let generation = cameraGeneration
    let fresh = NativeCaptureCamera(mode: mode, session: state.session, outputDirectory: destination) { [weak self] subject in
      guard let self, self.cameraGeneration == generation else { return }
      self.subject = subject
    } onFailure: { [weak self] error in
      guard let self, self.cameraGeneration == generation else { return }
      switch self.phase {
      case .loading, .camera: break
      default: return
      }
      self.reportError(error, step: .prepare)
      let camera = self.camera
      Task { await camera?.close() }
    }
    camera = fresh
    let prepared = try await fresh.prepare()
    try Task.checkCancellation()
    guard case .loading = phase else { throw CaptureCameraError.interrupted }
    controls = prepared
    phase = .camera
  }

  private func requireFreshSession(_ state: CaptureSessionState) throws {
    guard state.uploadState != .expired else { throw CaptureError.sessionExpired }
    guard state.uploadState == .pending, !state.videoConfirmed, state.expectedPhotoCount == nil,
          state.confirmedPhotoCount == 0 else { throw NativeCaptureError.unfinishedSession }
  }

  private func saveReview() async throws {
    guard let captured = media else { throw CaptureError.localMediaUnavailable }
    let timing = captureSession.map { CaptureUploadTiming(sessionId: $0.id, stage: "local_save", bytes: captured.video.sizeBytes,
                                                        photoCount: captured.photos.count) }
    var succeeded = false
    defer { timing?.finish(succeeded) }
    if let draftLease {
      guard let captureSession else { throw CaptureError.localDraftUnavailable }
      media = try await CaptureDraftDisk.shared.seal(captured, session: captureSession, lease: draftLease)
      isDraftSaved = true
    }
    try Task.checkCancellation()
    phase = .review
    succeeded = true
  }

  private func submitReadyMedia() async throws {
    guard let media else { throw CaptureError.localMediaUnavailable }
    if let draftLease { try await CaptureDraftDisk.shared.approve(draftLease) }
    try Task.checkCancellation()
    let submitted = try await client.submitCapture(media) { [weak self] progress in
      Task { @MainActor in
        guard let self, case .uploading = self.phase else { return }
        self.phase = .uploading(progress)
      }
    }
    recognitionId = submitted.recognitionId
    reportSubmission(submitted)
    await recordAcceptedMedia()
    try Task.checkCancellation()
    if returnWhen == .submitted { await returnSubmission(submitted); return }
    try await observeRecognition()
  }

  private func observeRecognition() async throws {
    phase = .recognizing(nil)
    if returnWhen == .submitted {
      let recognition = try await client.getRecognition()
      try Task.checkCancellation()
      let submission = CaptureSubmission(recognitionId: recognition.id, status: recognition.status)
      reportSubmission(submission)
      await returnSubmission(submission)
      return
    }
    let result = try await client.waitForResult { [weak self] update in
      Task { @MainActor in
        guard let self, case .recognizing(let current) = self.phase,
              (current?.version ?? 0) <= update.version else { return }
        self.reportSubmission(CaptureSubmission(recognitionId: update.id, status: update.status))
        self.phase = .recognizing(update)
      }
    }
    try Task.checkCancellation()
    reportResult(result)
    if autoClose { await finish(.completed(result)) }
    else { phase = .result(result) }
  }

  func completeResult(_ result: CaptureRecognition) {
    guard case .result = phase else { return }
    Task { await finish(.completed(result)) }
  }

  private func returnSubmission(_ submission: CaptureSubmission) async {
    if autoClose { await finish(.submitted(submission)) }
    else { phase = .submitted(submission) }
  }

  private func finish(_ outcome: CaptureViewOutcome) async {
    guard !closing else { return }
    closing = true
    phase = .ending
    if case .completed(let result) = outcome, let taskQueue, let draftLease {
      try? await CaptureDraftDisk.shared.saveCompleted(result, lease: draftLease)
      taskQueue.remember(result, environmentId: draftLease.scope.environmentId, client: client)
    } else if taskQueue == nil, let draftLease {
      await CaptureDraftDisk.shared.consume(draftLease)
    }
    await releaseDraft()
    if case .submitted = outcome { taskQueue?.start() }
    onFinished(outcome)
  }

  private func changeControls(_ action: @escaping @MainActor (NativeCaptureCamera) async throws -> CaptureCameraControlState) {
    guard isCameraReady, let camera else { return }
    let generation = cameraGeneration
    controlsBusy = true
    controlOperation = Task {
      defer { controlsBusy = false; controlOperation = nil }
      do {
        let updated = try await action(camera)
        if !closing, cameraGeneration == generation { controls = updated }
      } catch {
        if !closing, case .camera = phase {
          await releaseCamera()
          if !closing { reportError(error, step: .prepare) }
        }
      }
    }
  }

  private func releaseCamera() async {
    cameraGeneration += 1
    if requestedTorch != nil {
      controlOperation?.cancel()
      controlOperation = nil
      requestedTorch = nil
      controlsBusy = false
    }
    let owner = camera
    camera = nil
    controls = nil
    subject = CaptureSubject()
    await owner?.close()
  }

  private func recordAcceptedMedia() async {
    if let draftLease, let captureSession, let recognitionId {
      let acceptedMode = media.map { $0.photos.isEmpty ? CaptureInputMode.videoOnly : .videoWithPhotos } ?? mode
      let receipt = CaptureDraftReceipt(sessionId: captureSession.id, environmentId: captureSession.environmentId,
                                        expiresAt: captureSession.expiresAt, mode: acceptedMode, recognitionId: recognitionId,
                                        createdAt: Date())
      try? await CaptureDraftDisk.shared.markAccepted(receipt, lease: draftLease)
    } else {
      media?.removeLocalFiles()
    }
    media = nil
    isDraftSaved = false
  }

  private func releaseDraft() async {
    if let draftLease { await CaptureDraftDisk.shared.release(draftLease) }
    draftLease = nil
  }

  private var progressStage: CaptureViewEvent.Stage? {
    switch phase {
    case .connecting: return .connecting
    case .loading: return .preparing
    case .camera: return .ready
    case .recording: return .capturing
    case .saving: return .saving
    case .review: return .reviewing
    case .uploading: return .uploading
    case .recognizing: return .recognizing
    case .queued: return .queued
    default: return nil
    }
  }

  private func publishProgress() {
    guard !closing, let stage = progressStage else { return }
    switch phase {
    case .uploading(let upload): emitProgress(stage, upload: upload)
    case .recognizing(let update): emitProgress(stage, update: update)
    default: emitProgress(stage)
    }
  }

  private func emitProgress(_ stage: CaptureViewEvent.Stage, upload: CaptureUploadProgress? = nil, update: CaptureRecognition? = nil) {
    guard let onEvent else { return }
    let event = CaptureViewEvent(.progress, sessionId: client.initialSession.id, recognitionId: recognitionId,
                                 stage: stage, upload: upload, update: update)
    guard !event.matchesProgress(lastProgress) else { return }
    lastProgress = event
    onEvent(event)
  }

  private func reportSubmission(_ submission: CaptureSubmission) {
    guard emittedSubmission != submission.recognitionId else { return }
    emittedSubmission = submission.recognitionId
    recognitionId = submission.recognitionId
    onEvent?(.init(.submitted, sessionId: submission.recognitionId, recognitionId: submission.recognitionId, status: submission.status))
  }

  private func reportResult(_ result: CaptureRecognition, includeSubmission: Bool = true) {
    guard emittedResult != result.id else { return }
    emittedResult = result.id
    if includeSubmission { reportSubmission(CaptureSubmission(recognitionId: result.id, status: result.status)) }
    onEvent?(.init(.completed, sessionId: result.id, update: result))
  }

  private func reportError(_ error: Error, step: Step) {
    let display = failure(for: error, step: step)
    let capture = error as? CaptureError
    let code: String
    switch error {
    case CaptureCameraError.cameraPermissionDenied: code = "CAMERA_PERMISSION_DENIED"
    case CaptureCameraError.microphonePermissionDenied: code = "MICROPHONE_PERMISSION_DENIED"
    case is CaptureCameraError: code = "CAPTURE_FAILED"
    case NativeCaptureError.noPhotos: code = "NO_CAMERA_PHOTOS"
    default: code = capture?.eventCode ?? "UNKNOWN_ERROR"
    }
    let retryAfterMs = capture?.retryAfter.flatMap { Int64(exactly: ($0 * 1_000).rounded()) }
    let stage = progressStage
    phase = .failure(display)
    onEvent?(.init(.error, sessionId: client.initialSession.id, recognitionId: recognitionId, stage: stage, code: code,
                   recovery: display.retry == nil ? capture?.recovery ?? .none : .retry, retryAfterMs: retryAfterMs))
  }

  private func failure(for error: Error, step: Step) -> Failure {
    if case CaptureError.network = error, case .connecting = phase {
      return Failure(message: "capture.error.sessionConnection", retry: step)
    }
    switch error {
    case CaptureCameraError.cameraPermissionDenied, CaptureCameraError.microphonePermissionDenied:
      return Failure(message: "capture.error.permission", retry: .prepare, settings: true)
    case CaptureCameraError.missingPermissionDescription:
      return Failure(message: "capture.error.configuration", retry: nil)
    case is CaptureCameraError:
      return Failure(message: "capture.error.camera", retry: .prepare, overCamera: true)
    case NativeCaptureError.noPhotos:
      return Failure(message: "capture.error.noPhotos", retry: .prepare)
    case NativeCaptureError.photoFailed:
      return Failure(message: "capture.error.media", retry: .prepare)
    case NativeCaptureError.unfinishedSession, CaptureError.sessionExpired, CaptureError.sessionClosed, CaptureError.mediaAlreadyAssigned:
      return Failure(message: "capture.error.session", retry: nil)
    case CaptureError.invalidConfiguration, CaptureError.unsupportedAPIVersion:
      return Failure(message: "capture.error.configuration", retry: nil)
    case CaptureError.recognitionTimeout:
      return Failure(message: "capture.error.timeout", retry: .recognition)
    case CaptureError.localMediaUnavailable:
      return Failure(message: "capture.error.media", retry: step == .prepare ? .prepare : nil)
    case CaptureError.localDraftUnavailable:
      return Failure(message: "capture.error.draft", retry: step)
    case CaptureError.operationInProgress:
      return Failure(message: "capture.error.active", retry: step)
    case let error as CaptureError where error.recovery == .newSession:
      return Failure(message: "capture.error.session", retry: nil)
    case CaptureError.api(_, _, .none, _):
      return Failure(message: "capture.error.unavailable", retry: nil)
    default:
      return Failure(message: "capture.error.retry", retry: step)
    }
  }
}
