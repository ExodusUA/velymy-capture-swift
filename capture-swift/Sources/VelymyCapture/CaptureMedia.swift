import Foundation

public struct CaptureUploadFile: Equatable, Sendable {
  public let url: URL
  public let fileName: String
  public let contentType: String
  public let sizeBytes: Int

  /// Record the size with the capture metadata so a retry can verify the same local file.
  public init(url: URL, contentType: String, sizeBytes: Int, fileName: String? = nil) throws {
    let name = fileName ?? url.lastPathComponent
    guard url.isFileURL, sizeBytes > 0, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name.utf16.count <= 255,
          !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || $0 == "/" || $0 == "\\" }) else {
      throw CaptureError.invalidConfiguration
    }
    self.url = url
    self.fileName = name
    self.contentType = contentType
    self.sizeBytes = sizeBytes
  }

  func verifySource() throws {
    guard try Self.fileSize(at: url) == sizeBytes else { throw CaptureError.localMediaUnavailable }
  }

  static func fileSize(at url: URL) throws -> Int {
    guard let properties = try? FileManager.default.attributesOfItem(atPath: url.path),
          properties[.type] as? FileAttributeType == .typeRegular,
          let size = (properties[.size] as? NSNumber)?.intValue, size > 0 else {
      throw CaptureError.localMediaUnavailable
    }
    return size
  }
}

public struct CapturePhoto: Equatable, Sendable {
  public let clientPhotoId: UUID
  public let file: CaptureUploadFile
  public let width: Int
  public let height: Int
  public let videoOffsetMs: Int?

  public init(clientPhotoId: UUID, file: CaptureUploadFile, width: Int, height: Int, videoOffsetMs: Int? = nil) {
    self.clientPhotoId = clientPhotoId
    self.file = file
    self.width = width
    self.height = height
    self.videoOffsetMs = videoOffsetMs
  }

  func metadata(writeOnce: Bool? = nil) -> PhotoManifestItem {
    PhotoManifestItem(clientPhotoId: clientPhotoId.wireValue, width: width, height: height,
                      sizeBytes: file.sizeBytes, videoOffsetMs: videoOffsetMs, writeOnce: writeOnce)
  }
}

struct PhotoManifestItem: Encodable, Sendable {
  let clientPhotoId: String
  let width: Int
  let height: Int
  let sizeBytes: Int
  let videoOffsetMs: Int?
  let writeOnce: Bool?
}

public struct CaptureMedia: Equatable, Sendable {
  public let video: CaptureUploadFile
  public let photos: [CapturePhoto]

  public init(video: CaptureUploadFile, photos: [CapturePhoto] = []) {
    self.video = video
    self.photos = photos.sorted { $0.clientPhotoId.wireValue < $1.clientPhotoId.wireValue }
  }

  func validate(against caps: CaptureSession.Capabilities) throws {
    let mode: CaptureInputMode = photos.isEmpty ? .videoOnly : .videoWithPhotos
    guard Self.videoExtensions[video.contentType]?.contains((video.fileName as NSString).pathExtension.lowercased()) == true,
          caps.inputModes.contains(mode), photos.count <= caps.maxPhotos,
          Set(photos.map(\.clientPhotoId)).count == photos.count else {
      throw CaptureError.invalidConfiguration
    }
    var remainingBytes = caps.maxTotalPhotoBytes
    for photo in photos {
      guard photo.file.contentType == "image/jpeg",
            (1...caps.maxPhotoDimension).contains(photo.width), (1...caps.maxPhotoDimension).contains(photo.height),
            photo.width <= caps.maxPhotoPixels / photo.height, photo.file.sizeBytes <= caps.maxPhotoBytes,
            photo.file.sizeBytes <= remainingBytes, (0...86_400_000).contains(photo.videoOffsetMs ?? 0) else {
        throw CaptureError.invalidConfiguration
      }
      remainingBytes -= photo.file.sizeBytes
    }
  }

  private static let videoExtensions = [
    "video/mp4": ["mp4", "m4v"],
    "video/quicktime": ["mov", "qt"],
    "video/x-m4v": ["m4v"],
    "video/webm": ["webm"],
  ]
}

public struct CaptureUploadProgress: Sendable {
  public enum Media: Hashable, Sendable {
    case video
    case photo(UUID)
  }

  public let media: Media
  public let uploadedBytes: Int64
  public let totalBytes: Int64
  public var overallUploadedBytes: Int64? = nil
  public var overallTotalBytes: Int64? = nil

  var fraction: Double {
    min(1, Double(overallUploadedBytes ?? uploadedBytes) / Double(max(1, overallTotalBytes ?? totalBytes)))
  }
}
