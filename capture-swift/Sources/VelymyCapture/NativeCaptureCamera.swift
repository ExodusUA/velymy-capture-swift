@preconcurrency import AVFoundation
import Foundation
#if canImport(VelymyCaptureCameraCore)
import VelymyCaptureCameraCore
#endif

@MainActor
final class NativeCaptureCamera {
  let preview: AVCaptureVideoPreviewLayer
  private let camera: CaptureCameraSession
  private let capturePhotos: Bool
  private let capabilities: CaptureSession.Capabilities
  private let expiresAt: Date
  private let photos: NativeCapturePhotos?
  private var rotationCoordinator: AnyObject?
  private var rotationObservation: NSKeyValueObservation?
  private var rotationGeneration = 0
  private var closed = false

  init(mode: CaptureInputMode, session: CaptureSession, outputDirectory: URL?,
       onSubjectChanged: @escaping @MainActor (CaptureSubject) -> Void,
       onFailure: @escaping @MainActor (CaptureCameraError) -> Void) {
    capturePhotos = mode == .videoWithPhotos
    capabilities = session.capabilities
    expiresAt = session.expiresAt
    let photos = capturePhotos ? NativeCapturePhotos(capabilities: session.capabilities) : nil
    self.photos = photos
    camera = CaptureCameraSession(outputDirectory: outputDirectory, onSubjectChanged: { [weak photos] event in
      let subject = CaptureSubject(event)
      // Core delivers events on the main queue, including during teardown.
      MainActor.assumeIsolated {
        photos?.subject = subject
        onSubjectChanged(subject)
      }
    }, onFailure: { error in
      MainActor.assumeIsolated { onFailure(error) }
    })
    preview = camera.makePreviewLayer()
  }

  var maximumDuration: Int {
    min(capabilities.maxVideoDurationSeconds, CaptureCameraProfile.maximumDurationSeconds)
  }

  func prepare() async throws -> CaptureCameraControlState {
    let native = try await camera.prepare(photosDuringVideo: capturePhotos)
    guard native.primaryVideoProfile, !capturePhotos || (native.photosDuringVideo && native.subjectTracking) else {
      throw CaptureCameraError.unsupportedConfiguration
    }
    try await updatePreview()
    return try await camera.getControls()
  }

  func record(onPhotoSaved: @escaping (CapturePhoto) -> Void, onMovieFinished: () -> Void) async throws -> CaptureMedia {
    guard expiresAt > Date() else { throw CaptureError.sessionExpired }
    photos?.start(using: camera, onSaved: onPhotoSaved)
    var videoURL: URL?
    do {
      let url = try await camera.record(maximumDurationSeconds: maximumDuration)
      videoURL = url
      onMovieFinished()
      let capturedPhotos = try await photos?.finish() ?? []
      try Task.checkCancellation()
      guard !closed else { throw CancellationError() }
      guard !capturePhotos || !capturedPhotos.isEmpty else { throw NativeCaptureError.noPhotos }
      let video = try CaptureUploadFile(url: url, contentType: "video/quicktime", sizeBytes: CaptureUploadFile.fileSize(at: url))
      let media = CaptureMedia(video: video, photos: capturedPhotos)
      try media.validate(against: capabilities)
      return media
    } catch {
      if let videoURL { CaptureMedia.removeFile(at: videoURL) }
      await close()
      await photos?.discard()
      throw error
    }
  }

  func stopRecording() {
    photos?.stopScheduling()
    camera.stopRecording()
  }

  func setTorch(_ mode: AVCaptureDevice.TorchMode) async throws -> CaptureCameraControlState {
    try await camera.setTorchMode(mode)
  }

  func setZoom(_ zoom: Double) async throws -> CaptureCameraControlState {
    try await camera.setZoom(zoom)
  }

  func selectCamera(_ facing: CaptureCameraFacing) async throws -> CaptureCameraControlState {
    let controls = try await camera.selectCamera(.init(facing: facing))
    try await updatePreview()
    return controls
  }

  func close() async {
    if !closed {
      closed = true
      photos?.stopScheduling()
      rotationGeneration += 1
      rotationObservation?.invalidate()
      rotationObservation = nil
      rotationCoordinator = nil
      preview.session = nil
    }
    await camera.close()
  }

  private func updatePreview() async throws {
    let device = try await camera.preparedDevice()
    try Task.checkCancellation()
    guard !closed else { throw CancellationError() }
    rotationGeneration += 1
    let generation = rotationGeneration
    rotationObservation?.invalidate()
    if let connection = preview.connection, connection.isVideoMirroringSupported {
      connection.automaticallyAdjustsVideoMirroring = false
      connection.isVideoMirrored = device.position == .front
    }
    if #available(iOS 17, *) {
      let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview)
      let deviceID = device.uniqueID
      rotationCoordinator = coordinator
      applyRotation(coordinator.videoRotationAngleForHorizonLevelPreview, deviceID: deviceID)
      rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] coordinator, _ in
        let angle = coordinator.videoRotationAngleForHorizonLevelPreview
        Task { @MainActor in
          guard let self, self.rotationGeneration == generation else { return }
          self.applyRotation(angle, deviceID: deviceID)
        }
      }
    } else if preview.connection?.isVideoOrientationSupported == true {
      preview.connection?.videoOrientation = .portrait
    }
  }

  @available(iOS 17, *)
  private func applyRotation(_ angle: CGFloat, deviceID: String) {
    guard let connection = preview.connection, connection.isVideoRotationAngleSupported(angle) else { return }
    connection.videoRotationAngle = angle
    camera.updateAnalysisRotation(angle: angle, deviceID: deviceID)
  }
}

enum NativeCaptureError: Error {
  case noPhotos, photoFailed, unfinishedSession
}

extension CaptureMedia {
  func removeLocalFiles() {
    Self.removeFile(at: video.url)
    photos.forEach { Self.removeFile(at: $0.file.url) }
  }

  static func removeFile(at url: URL) { try? FileManager.default.removeItem(at: url) }
}
