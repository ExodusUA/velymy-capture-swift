import Foundation
#if canImport(VelymyCaptureCameraCore)
import VelymyCaptureCameraCore
#endif

struct CaptureSubject {
  let trackingId: Int?
  let timestamp: TimeInterval
  let visible: Bool
  let ready: Bool
  let unavailable: Bool
  let skipReason: String?
  let hasBounds: Bool
  let confidence: Double
  let frameSize: CGSize
  let bounds: CGRect?
  let state: String?

  init(_ event: [String: Any] = [:]) {
    trackingId = event["trackingId"] as? Int
    timestamp = (event["timestamp"] as? Double ?? 0) / 1_000
    visible = event["visible"] as? Bool == true
    skipReason = event["skipReason"] as? String
    hasBounds = event["bounds"] != nil
    confidence = (event["confidence"] as? NSNumber)?.doubleValue ?? 0
    state = event["state"] as? String
    frameSize = CGSize(width: event["frameWidth"] as? Double ?? 0, height: event["frameHeight"] as? Double ?? 0)
    if let value = event["bounds"] as? [String: Double], let x = value["x"], let y = value["y"],
       let width = value["width"], let height = value["height"] {
      bounds = CGRect(x: x, y: y, width: width, height: height)
    } else { bounds = nil }
    ready = event["ready"] as? Bool == true && state == "tracking" && hasBounds && confidence >= 0.6
    unavailable = state == "unavailable"
  }

  var isFresh: Bool { (0...1.2).contains(age) }
  var isFreshForReserve: Bool { (0...0.65).contains(age) }
  private var age: TimeInterval { Date().timeIntervalSince1970 - timestamp }
}

/// Schedules one shutter at a time. The camera core makes the final readiness and JPEG quality decisions.
@MainActor
final class NativeCapturePhotos {
  private struct Coverage {
    var confirmed = 0
    var candidates = 0
    var qualityRetries = 0
  }

  var subject = CaptureSubject()
  private let caps: CaptureSession.Capabilities
  private let clock = ContinuousClock()
  private var task: Task<Void, Never>?
  private var scheduling = false
  private var shutterInFlight = false
  private var failed = false
  private var failures = 0
  private var photos: [CapturePhoto] = []
  private var remainingBytes: Int
  private var coverage: [Int?: Coverage] = [:]
  private var lastProbe: ContinuousClock.Instant?

  init(capabilities: CaptureSession.Capabilities) {
    caps = capabilities
    remainingBytes = capabilities.maxTotalPhotoBytes
  }

  func start(using camera: CaptureCameraSession, onSaved: @escaping (CapturePhoto) -> Void) {
    scheduling = true
    task = Task { await run(camera, onSaved: onSaved) }
  }

  func stopScheduling() {
    scheduling = false
    // Cancelling capturePhoto itself closes the camera and may invalidate the recorded movie.
    if !shutterInFlight { task?.cancel() }
  }

  func finish() async throws -> [CapturePhoto] {
    stopScheduling()
    await task?.value
    guard !failed else { throw NativeCaptureError.photoFailed }
    return photos
  }

  func discard() async {
    stopScheduling()
    await task?.value
    photos.forEach { CaptureMedia.removeFile(at: $0.file.url) }
    photos.removeAll()
  }

  private func run(_ camera: CaptureCameraSession, onSaved: (CapturePhoto) -> Void) async {
    let startedAt = clock.now
    var lastShutter: ContinuousClock.Instant?
    var nextAttempt = startedAt.advanced(by: .milliseconds(150))
    while scheduling, photos.count < caps.maxPhotos, remainingBytes > 0 {
      // Also sample readiness during the normal cadence so a newly framed item can take priority.
      do { try await clock.sleep(until: min(nextAttempt, clock.now.advanced(by: .milliseconds(100)))) }
      catch { return }
      guard scheduling else { return }
      let now = clock.now
      let snapshot = subject
      if snapshot.unavailable { failed = true; return }
      let episode = coverage[snapshot.trackingId, default: Coverage()]
      let priority = episode.confirmed == 0 && episode.candidates < 3
      if now < nextAttempt {
        guard snapshot.isFresh, snapshot.ready, priority,
              let lastShutter, now >= lastShutter.advanced(by: .milliseconds(500)) else { continue }
      }

      let reason = snapshot.skipReason ?? "subject_not_ready"
      let canProbe = snapshot.isFreshForReserve && snapshot.hasBounds && snapshot.confidence >= 0.6 &&
        (reason == "subject_not_ready" || reason == "confirming") &&
        (lastProbe.map { now >= $0.advanced(by: .milliseconds(500)) } ?? true)
      let eligibleForReserve = reason == "exposure" || reason == "motion" || reason == "subject_motion"
      let reserveDelay: Duration = episode.confirmed == 0 ? .seconds(1) : .milliseconds(1_500)
      let reserve = snapshot.isFreshForReserve && snapshot.visible && eligibleForReserve &&
        now >= (lastShutter ?? startedAt).advanced(by: reserveDelay)
      guard (snapshot.isFresh && snapshot.ready) || canProbe || reserve else {
        nextAttempt = now.advanced(by: .milliseconds(200))
        continue
      }
      if canProbe { lastProbe = now }

      var options = CaptureCameraPhotoOptions()
      options.requireTrackedSubject = !reserve
      options.preferQuickCapture = episode.confirmed == 0
      options.retainRejectedPhoto = false
      // JPEG review uses the recorded exposure to verify the requested shutter.
      options.includeExif = true
      shutterInFlight = true
      do {
        let photo = try await camera.capturePhoto(options: options)
        if photo.url != nil || photo.qualityRejection != nil { lastShutter = now }
        nextAttempt = try handle(photo, subject: snapshot, at: now, onSaved: onSaved)
        failures = 0
      } catch CaptureCameraError.invalidState {
        // AVFoundation can still be starting the movie or already be finalizing it.
        nextAttempt = now.advanced(by: .milliseconds(200))
      } catch {
        if !scheduling { shutterInFlight = false; return }
        failures += 1
        if failures >= 3 { failed = true; shutterInFlight = false; return }
        nextAttempt = now.advanced(by: .milliseconds(200))
      }
      shutterInFlight = false
    }
  }

  private func handle(_ photo: CaptureCameraPhoto, subject: CaptureSubject,
                      at startedAt: ContinuousClock.Instant, onSaved: (CapturePhoto) -> Void) throws -> ContinuousClock.Instant {
    let nativeSubject = photo.diagnostics["subjectAtRequest"] as? [String: Any]
    let id = nativeSubject?["trackingId"] as? Int ?? subject.trackingId
    let quality = photo.diagnostics["quality"] as? [String: Any]
    let warnings = quality?["warnings"] as? [String] ?? []
    var episode = coverage[id, default: Coverage()]
    var saved = false
    if let url = photo.url {
      defer { if !saved { CaptureMedia.removeFile(at: url) } }
      if photo.skipReason == nil, photo.qualityRejection == nil,
         photo.width > 0, photo.height > 0,
         photo.width <= caps.maxPhotoDimension, photo.height <= caps.maxPhotoDimension,
         photo.width <= caps.maxPhotoPixels / photo.height {
        let size = try CaptureUploadFile.fileSize(at: url)
        if size <= caps.maxPhotoBytes, size <= remainingBytes {
          let file = try CaptureUploadFile(url: url, contentType: "image/jpeg", sizeBytes: size)
          let captured = CapturePhoto(clientPhotoId: UUID(), file: file, width: photo.width,
                                      height: photo.height, videoOffsetMs: photo.videoOffsetMs)
          photos.append(captured)
          onSaved(captured)
          remainingBytes -= size
          saved = true
          if quality?["qualityStatus"] as? String == "accepted", warnings.isEmpty {
            episode.confirmed += 1
            episode.qualityRetries = 0
          } else {
            episode.candidates += 1
          }
        }
      }
    }
    let retryableRejections = ["blur_or_insufficient_detail", "subject_missing", "subject_clipped", "exposure_not_applied", "hand_occlusion"]
    let retry = episode.qualityRetries < 2 &&
      (photo.qualityRejection.map { retryableRejections.contains($0) } ?? (saved && !warnings.isEmpty))
    if retry { episode.qualityRetries += 1 }
    coverage[id] = episode
    if retry { return startedAt.advanced(by: .milliseconds(500)) }
    return startedAt.advanced(by: .milliseconds(saved || photo.qualityRejection != nil ? 800 : 200))
  }
}
