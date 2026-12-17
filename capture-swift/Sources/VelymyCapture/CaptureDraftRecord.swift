import Foundation

struct CaptureTaskHistory: Sendable {
  let environmentId: UUID
  let result: CaptureRecognition
}

/// A draft identifier can be shared with the partner backend to resume the same capture session.
public struct CapturePendingDraft: Sendable {
  public let sessionId: UUID
  public let environmentId: UUID
  public let expiresAt: Date
  public let createdAt: Date?
  public let mode: CaptureInputMode
  public let isApproved: Bool
  public let recognitionId: UUID?
}

struct CaptureDraftReceipt: Codable, Sendable {
  let sessionId: UUID
  let environmentId: UUID
  let expiresAt: Date
  let mode: CaptureInputMode
  let recognitionId: UUID
  var createdAt: Date? = nil

  var summary: CapturePendingDraft {
    CapturePendingDraft(sessionId: sessionId, environmentId: environmentId, expiresAt: expiresAt, createdAt: createdAt,
                        mode: mode, isApproved: true, recognitionId: recognitionId)
  }

  func matches(_ scope: CaptureDraftScope) -> Bool {
    sessionId == scope.sessionId && environmentId == scope.environmentId && recognitionId == scope.sessionId
  }
}

struct CaptureDraftRecord: Codable, Sendable {
  private struct File: Codable {
    let name: String
    let size: Int
    let kind: String?

    init(_ file: CaptureUploadFile) {
      name = file.fileName
      size = file.sizeBytes
      kind = file.contentType
    }

    func restore(in directory: URL, extension expected: String, contentType: String) throws -> CaptureUploadFile {
      let suffix = ".\(expected)"
      guard name.hasSuffix(suffix), UUID(uuidString: String(name.dropLast(suffix.count))) != nil else {
        throw CaptureError.localDraftUnavailable
      }
      return try CaptureUploadFile(url: directory.appending(path: name), contentType: contentType, sizeBytes: size)
    }
  }

  private struct Photo: Codable {
    let id: UUID
    let file: File
    let width: Int
    let height: Int
    let videoOffsetMs: Int?

    init(_ photo: CapturePhoto) {
      id = photo.clientPhotoId
      file = File(photo.file)
      width = photo.width
      height = photo.height
      videoOffsetMs = photo.videoOffsetMs
    }
  }

  private let version: Int
  let sessionId: UUID
  let environmentId: UUID
  let expiresAt: Date
  let createdAt: Date?
  var isApproved: Bool
  private let video: File
  private let photos: [Photo]

  init(session: CaptureSession, media: CaptureMedia) {
    version = 1
    sessionId = session.id
    environmentId = session.environmentId
    expiresAt = session.expiresAt
    createdAt = Date()
    isApproved = false
    video = File(media.video)
    photos = media.photos.map(Photo.init)
  }

  var summary: CapturePendingDraft {
    CapturePendingDraft(sessionId: sessionId, environmentId: environmentId, expiresAt: expiresAt, createdAt: createdAt,
                        mode: photos.isEmpty ? .videoOnly : .videoWithPhotos, isApproved: isApproved, recognitionId: nil)
  }

  func matches(_ scope: CaptureDraftScope) -> Bool {
    version == 1 && sessionId == scope.sessionId && environmentId == scope.environmentId
  }

  func media(in directory: URL) throws -> CaptureMedia {
    let isMP4 = video.kind == "video/mp4"
    let video = try video.restore(in: directory, extension: isMP4 ? "mp4" : "mov",
                                  contentType: isMP4 ? "video/mp4" : "video/quicktime")
    let frames = try photos.map { photo in
      let file = try photo.file.restore(in: directory, extension: "jpg", contentType: "image/jpeg")
      return CapturePhoto(clientPhotoId: photo.id, file: file, width: photo.width, height: photo.height,
                          videoOffsetMs: photo.videoOffsetMs)
    }
    return CaptureMedia(video: video, photos: frames)
  }
}

extension CaptureMedia {
  var files: [CaptureUploadFile] { [video] + photos.map(\.file) }
}
