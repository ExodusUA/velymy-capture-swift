import Foundation

/// A client for a single partner-issued capture session. Create a new client when the partner account changes.
public actor CaptureClient {
  nonisolated let initialSession: CaptureSession
  public nonisolated var sessionId: UUID { initialSession.id }
  private var session: CaptureSession
  private let http: CaptureHTTP
  private var assignedMedia: CaptureMedia?
  private var isSubmitting = false
  private(set) var submittedRecognitionId: UUID?

  public init(bundle: CaptureSessionBundle,
              refreshCredentials: @escaping @Sendable (UUID) async throws -> CaptureCredentials) throws {
    try bundle.session.validate()
    try Self.validateAPIURL(bundle.apiUrl)
    guard bundle.credentials.matches(bundle.session.id) else { throw CaptureError.invalidConfiguration }
    session = bundle.session
    initialSession = bundle.session
    let credentials = CaptureCredentialStore(sessionId: bundle.session.id, expiresAt: bundle.session.expiresAt,
                                             credentials: bundle.credentials, refresh: refreshCredentials)
    http = CaptureHTTP(baseURL: bundle.apiUrl, sessionId: session.id, credentials: credentials)
  }

  /// Reauthorizes the original session through the partner backend before opening its local draft.
  public static func resume(draft: CapturePendingDraft, apiUrl: URL, credentials: CaptureCredentials? = nil,
                            refreshCredentials: @escaping @Sendable (UUID) async throws -> CaptureCredentials) async throws -> CaptureClient {
    try validateAPIURL(apiUrl)
    guard draft.expiresAt > Date() else { throw CaptureError.sessionExpired }
    try Task.checkCancellation()
    let renewed: CaptureCredentials
    do {
      if let credentials { renewed = credentials }
      else { renewed = try await refreshCredentials(draft.sessionId) }
    }
    catch {
      try Task.checkCancellation()
      throw CaptureError.credentialsUnavailable
    }
    try Task.checkCancellation()
    guard renewed.matches(draft.sessionId), renewed.tokenExpiresAt > Date() else {
      throw CaptureError.credentialsUnavailable
    }
    let credentials = CaptureCredentialStore(sessionId: draft.sessionId, expiresAt: draft.expiresAt,
                                             credentials: renewed, refresh: refreshCredentials)
    let http = CaptureHTTP(baseURL: apiUrl, sessionId: draft.sessionId, credentials: credentials)
    let state = try await readSession(http: http, sessionId: draft.sessionId, environmentId: draft.environmentId)
    return CaptureClient(session: state.session, http: http)
  }

  private init(session: CaptureSession, http: CaptureHTTP) {
    self.session = session
    initialSession = session
    self.http = http
  }

  public func getSession() async throws -> CaptureSessionState {
    let state = try await Self.readSession(http: http, sessionId: session.id, environmentId: session.environmentId)
    session = state.session
    return state
  }

  private static func validateAPIURL(_ url: URL) throws {
    guard (try? CaptureWire.httpURL(url)) != nil, url.query == nil, url.fragment == nil else {
      throw CaptureError.invalidConfiguration
    }
  }

  private static func readSession(http: CaptureHTTP, sessionId: UUID, environmentId: UUID) async throws -> CaptureSessionState {
    let state = try await http.get("session", as: CaptureSessionState.self)
    try state.session.validate()
    guard state.session.id == sessionId, state.session.environmentId == environmentId,
          state.recognitionId == nil || state.recognitionId == sessionId,
          (state.expectedPhotoCount ?? 0) >= 0, state.confirmedPhotoCount >= 0 else {
      throw CaptureError.invalidResponse
    }
    return state
  }

  /// Upload reviewed media, seal the photo manifest and submit this session for recognition.
  /// Retry with the same files and photo IDs. A cancelled caller may check the same session again.
  public func submitCapture(_ media: CaptureMedia,
                            onUploadProgress: (@Sendable (CaptureUploadProgress) -> Void)? = nil) async throws -> CaptureSubmission {
    guard !isSubmitting else { throw CaptureError.operationInProgress }
    if let assignedMedia, assignedMedia != media { throw CaptureError.mediaAlreadyAssigned }
    isSubmitting = true
    let timing = CaptureUploadTiming(sessionId: session.id, stage: "upload_total", bytes: media.video.sizeBytes, photoCount: media.photos.count)
    var succeeded = false
    defer { isSubmitting = false; timing.finish(succeeded) }

    let state = try await getSession()
    submittedRecognitionId = state.recognitionId
    if state.recognitionId != nil, state.uploadState != .uploading {
      let accepted = try await acceptedSubmission()
      succeeded = true
      return accepted
    }
    guard state.uploadState != .expired else { throw CaptureError.sessionExpired }
    guard state.uploadState != .partial, state.uploadState != .abandoned else { throw CaptureError.sessionClosed }
    try media.validate(against: state.session.capabilities)
    if let expectedCount = state.expectedPhotoCount, expectedCount != media.photos.count {
      throw CaptureError.mediaAlreadyAssigned
    }

    if !state.videoConfirmed { try media.video.verifySource() }
    assignedMedia = media

    let reporter = onUploadProgress.map { CaptureUploadProgressReporter(media: media, onProgress: $0) }
    let progress = reporter.map { reporter in { @Sendable (value: CaptureUploadProgress) in reporter.report(value) } }
    let videoBytes = Int64(media.video.sizeBytes)
    let manifest = Manifest(photos: media.photos.map { $0.metadata() })
    async let seal: UploadSnapshot? = state.session.capabilities.canPreuploadPhotos == true
      ? http.post("manifest", body: manifest, as: UploadSnapshot.self) : nil
    if !state.videoConfirmed {
      let writeOnce = try await transferFile(media.video, media: .video, path: "video", metadata: VideoMetadata(file: media.video),
                                             onProgress: progress)
      if writeOnce != nil { _ = try await confirm(path: "video") }
    }
    progress?(CaptureUploadProgress(media: .video, uploadedBytes: videoBytes, totalBytes: videoBytes))

    let sealed: UploadSnapshot
    if let parallel = try await seal { sealed = parallel }
    else { sealed = try await http.post("manifest", body: manifest, as: UploadSnapshot.self) }
    guard sealed.id == session.id, sealed.expectedPhotoCount == media.photos.count else { throw CaptureError.invalidResponse }
    let earlySubmission: CaptureSubmission?
    if state.recognitionId != nil { earlySubmission = try await acceptedSubmission() }
    else if state.session.capabilities.canSubmitBeforePhotosFinish == true { earlySubmission = try await submit() }
    else { earlySubmission = nil }

    if sealed.uploadState != .completed {
      try await uploadPhotos(media.photos, preuploaded: sealed.preuploadedPhotoIds ?? [], onProgress: progress)
      let finished = try await http.post("finish", body: Finish(), as: UploadSnapshot.self)
      guard finished.id == session.id, finished.uploadState == .completed,
            finished.expectedPhotoCount == media.photos.count, finished.confirmedPhotoCount == media.photos.count else {
        throw CaptureError.invalidResponse
      }
    }
    let submission: CaptureSubmission
    if let earlySubmission { submission = earlySubmission } else { submission = try await submit() }
    succeeded = true
    return submission
  }

  /// Transfer a captured JPEG without registering it in the approved manifest.
  public func preuploadPhoto(_ photo: CapturePhoto) async throws {
    guard session.capabilities.canPreuploadPhotos == true else { return }
    _ = try await transferFile(photo.file, media: .photo(photo.clientPhotoId), path: "photos/\(photo.clientPhotoId.wireValue)",
                               metadata: photo.metadata(), preupload: true, onProgress: nil)
  }

  private func uploadPhotos(_ photos: [CapturePhoto], preuploaded: Set<UUID>,
                            onProgress: (@Sendable (CaptureUploadProgress) -> Void)?) async throws {
    let transfers = CapturePhotoTransferSlots()
    let workerCount = 4
    try await withThrowingTaskGroup(of: Void.self) { group in
      var remaining = photos.dropFirst(workerCount).makeIterator()
      for photo in photos.prefix(workerCount) {
        enqueuePhoto(photo, preuploaded: preuploaded.contains(photo.clientPhotoId), transfers: transfers, in: &group, onProgress: onProgress)
      }
      while try await group.next() != nil {
        if let photo = remaining.next() {
          enqueuePhoto(photo, preuploaded: preuploaded.contains(photo.clientPhotoId), transfers: transfers, in: &group, onProgress: onProgress)
        }
      }
    }
  }

  private func enqueuePhoto(_ photo: CapturePhoto, preuploaded: Bool, transfers: CapturePhotoTransferSlots,
                            in group: inout ThrowingTaskGroup<Void, any Error>,
                            onProgress: (@Sendable (CaptureUploadProgress) -> Void)?) {
    group.addTask {
      let media = CaptureUploadProgress.Media.photo(photo.clientPhotoId)
      let path = "photos/\(photo.clientPhotoId.wireValue)"
      let confirmed = preuploaded ? try await self.confirm(path: path, writeOnce: true, allowMissing: true) : false
      if !confirmed {
        let writeOnce = try await transfers.run {
          try await self.transferFile(photo.file, media: media, path: path, metadata: WriteOncePhotoRequest(), onProgress: onProgress)
        }
        if let writeOnce { _ = try await self.confirm(path: path, writeOnce: writeOnce) }
      }
      let size = Int64(photo.file.sizeBytes)
      onProgress?(CaptureUploadProgress(media: media, uploadedBytes: size, totalBytes: size))
    }
  }

  public func getRecognition() async throws -> CaptureRecognition {
    let recognition = try await http.get("recognition", as: CaptureRecognition.self)
    guard recognition.id == session.id else { throw CaptureError.invalidResponse }
    return recognition
  }

  public func getMedia(_ mediaId: UUID) async throws -> CaptureRecognitionMedia {
    let media = try await http.get("media/\(mediaId.wireValue)", as: CaptureRecognitionMedia.self)
    guard media.reference.id == mediaId else { throw CaptureError.invalidResponse }
    return media
  }

  /// Returns completed, partially completed or failed recognitions. Cancelling the task only stops local waiting.
  public func waitForResult(interval: Duration = .seconds(2), timeout: Duration = .seconds(600),
                            onUpdate: (@Sendable (CaptureRecognition) -> Void)? = nil) async throws -> CaptureRecognition {
    guard interval > .zero, timeout > .zero else { throw CaptureError.invalidConfiguration }
    return try await withThrowingTaskGroup(of: CaptureRecognition.self) { group in
      group.addTask {
        guard try await self.getSession().recognitionId != nil else { throw CaptureError.sessionNotReady }
        while true {
          let recognition = try await self.getRecognition()
          try Task.checkCancellation()
          onUpdate?(recognition)
          if recognition.status.isTerminal { return recognition }
          try await Task.sleep(for: interval)
        }
      }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw CaptureError.recognitionTimeout
      }
      defer { group.cancelAll() }
      guard let result = try await group.next() else { throw CancellationError() }
      return result
    }
  }

  private func submit() async throws -> CaptureSubmission {
    var attempt = 0
    while true {
      do {
        let submission = try await http.post("submit", retry: false, as: CaptureSubmission.self)
        guard submission.recognitionId == session.id else { throw CaptureError.invalidResponse }
        submittedRecognitionId = submission.recognitionId
        return submission
      } catch let error as CaptureError {
        // A failed response can arrive after the backend accepted and billed the submission.
        if error.requiresSubmitReconciliation, try await getSession().recognitionId != nil {
          return try await acceptedSubmission()
        }
        try await CaptureWire.pauseBeforeRetry(error, attempt: attempt,
          timing: CaptureUploadTiming(sessionId: session.id, stage: "submit_retry", attempt: attempt + 1))
        attempt += 1
      }
    }
  }

  private func acceptedSubmission() async throws -> CaptureSubmission {
    let recognition = try await getRecognition()
    submittedRecognitionId = recognition.id
    return CaptureSubmission(recognitionId: recognition.id, status: recognition.status)
  }

  private func confirm(path: String, writeOnce: Bool = false, allowMissing: Bool = false) async throws -> Bool {
    let confirmation: Confirmation
    if writeOnce {
      confirmation = try await http.post("\(path)/confirm", body: WriteOncePhotoRequest(allowMissing: allowMissing ? true : nil), as: Confirmation.self)
    } else {
      confirmation = try await http.post("\(path)/confirm", as: Confirmation.self)
    }
    guard confirmation.confirmed || allowMissing else { throw CaptureError.invalidResponse }
    return confirmation.confirmed
  }

  private func transferFile<Metadata: Encodable & Sendable>(_ file: CaptureUploadFile, media: CaptureUploadProgress.Media,
    path: String, metadata: Metadata, preupload: Bool = false,
    onProgress: (@Sendable (CaptureUploadProgress) -> Void)?) async throws -> Bool? {
    var renewed = false
    var attempt = 0
    var putAttempt = 0
    let targetPath = preupload ? "\(path)/preupload" : "\(path)/upload"
    while true {
      let target = try await http.post(targetPath, body: metadata, as: UploadTarget.self)
      guard !preupload || (target.writeOnce == true && target.confirmed != true) else { throw CaptureError.invalidResponse }
      if target.confirmed == true { return nil }
      guard let url = target.uploadUrl, let expiration = target.expiresAt else { throw CaptureError.invalidResponse }
      let uploadURL = try CaptureWire.httpURL(url)
      do {
        guard expiration > Date() else { throw CaptureError.uploadURLExpired }
        putAttempt += 1
        try await http.upload(file, to: uploadURL, writeOnce: target.writeOnce == true, attempt: putAttempt, media: media,
                              preupload: preupload, onProgress: onProgress)
      } catch let error as CaptureError {
        if case .localMediaUnavailable = error { throw error }
        if expiration <= Date() {
          guard !renewed else { throw CaptureError.uploadURLExpired }
          renewed = true
          continue
        }
        let photoId: String?
        if case .photo(let id) = media { photoId = id.wireValue } else { photoId = nil }
        let stage = preupload ? "photo_preupload_put_retry" : photoId == nil ? "video_put_retry" : "photo_put_retry"
        try await CaptureWire.pauseBeforeRetry(error, attempt: attempt,
          timing: CaptureUploadTiming(sessionId: session.id, stage: stage,
                                      photoId: photoId, attempt: attempt + 1))
        attempt += 1
        continue
      }
      return target.writeOnce == true
    }
  }
}

private struct VideoMetadata: Encodable, Sendable {
  let fileName: String
  let contentType: String
  let sizeBytes: Int
  let writeOnce = true

  init(file: CaptureUploadFile) {
    fileName = file.fileName
    contentType = file.contentType
    sizeBytes = file.sizeBytes
  }
}

private struct UploadTarget: Decodable {
  let confirmed: Bool?
  let uploadUrl: URL?
  let expiresAt: Date?
  let writeOnce: Bool?
}

private struct Confirmation: Decodable {
  let confirmed: Bool
}

private struct WriteOncePhotoRequest: Encodable, Sendable {
  let writeOnce = true
  var allowMissing: Bool? = nil
}

private struct Manifest: Encodable, Sendable {
  let photos: [PhotoManifestItem]
}

private struct Finish: Encodable, Sendable {
  let state = "completed"
}

private struct UploadSnapshot: Decodable {
  let id: UUID
  let uploadState: CaptureSessionState.UploadState
  let expectedPhotoCount: Int?
  let confirmedPhotoCount: Int
  let preuploadedPhotoIds: Set<UUID>?
}
