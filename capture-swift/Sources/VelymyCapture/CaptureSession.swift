import Foundation

public enum CaptureInputMode: String, Codable, Sendable {
  case videoWithPhotos = "video_with_photos"
  case videoOnly = "video_only"
}

public struct CaptureSession: Decodable, Sendable {
  public static let supportedAPIVersion = "2026-12-07"

  public struct Options: Decodable, Sendable {
    public let recognitionMode: String
    public let locale: String
    public let currency: String
  }

  public struct Capabilities: Decodable, Sendable {
    public let inputModes: [CaptureInputMode]
    public let recognitionModes: [String]
    public let requiresVideo: Bool
    public let canCancelRecognition: Bool
    public let canSubmitBeforePhotosFinish: Bool?
    public let canPreuploadPhotos: Bool?
    public let maxVideoDurationSeconds: Int
    public let maxProductsPerRecognition: Int?
    public let maxPhotos: Int
    public let maxPhotoBytes: Int
    public let maxTotalPhotoBytes: Int
    public let maxPhotoDimension: Int
    public let maxPhotoPixels: Int
  }

  public let id: UUID
  public let environmentId: UUID
  public let apiVersion: String
  public let expiresAt: Date
  public let externalReference: String?
  public let options: Options
  public let capabilities: Capabilities

  func validate() throws {
    guard apiVersion == Self.supportedAPIVersion else { throw CaptureError.unsupportedAPIVersion }
    let caps = capabilities
    guard caps.requiresVideo, !caps.canCancelRecognition, !caps.inputModes.isEmpty,
          caps.recognitionModes.contains(options.recognitionMode),
          caps.maxVideoDurationSeconds > 0, (caps.maxProductsPerRecognition ?? 1) > 0,
          caps.maxPhotos >= 0, caps.maxPhotoBytes > 0,
          caps.maxTotalPhotoBytes > 0, caps.maxPhotoDimension > 0, caps.maxPhotoPixels > 0 else {
      throw CaptureError.invalidResponse
    }
  }
}

public struct CaptureCredentials: Decodable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public let id: UUID
  public let sdkToken: String
  public let tokenExpiresAt: Date

  public var description: String { "CaptureCredentials(id: \(id), tokenExpiresAt: \(tokenExpiresAt))" }
  public var debugDescription: String { description }

  public static func decode(_ data: Data) throws -> Self {
    try CaptureWire.decode(Self.self, from: data)
  }

  func matches(_ sessionId: UUID) -> Bool {
    let prefix = "vly_sdk_\(sessionId.wireValue)."
    guard id == sessionId, sdkToken.hasPrefix(prefix) else { return false }
    let secret = sdkToken.utf8.dropFirst(prefix.utf8.count)
    return secret.count == 43 && secret.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    }
  }
}

/// Payload issued by the partner backend for a single capture session.
public struct CaptureSessionBundle: Decodable, Sendable {
  public let session: CaptureSession
  public let credentials: CaptureCredentials
  public let apiUrl: URL

  public static func decode(_ data: Data) throws -> Self {
    try CaptureWire.decode(Self.self, from: data)
  }
}

public struct CaptureSessionState: Decodable, Sendable {
  public enum UploadState: String, Decodable, Sendable {
    case pending, uploading, completed, partial, abandoned, expired
  }

  public let session: CaptureSession
  public let uploadState: UploadState
  public let expectedPhotoCount: Int?
  public let confirmedPhotoCount: Int
  public let videoConfirmed: Bool
  public let recognitionId: UUID?

  private enum CodingKeys: String, CodingKey {
    case uploadState, expectedPhotoCount, confirmedPhotoCount, videoConfirmed, recognitionId
  }

  public init(from decoder: Decoder) throws {
    session = try CaptureSession(from: decoder)
    let values = try decoder.container(keyedBy: CodingKeys.self)
    uploadState = try values.decode(UploadState.self, forKey: .uploadState)
    expectedPhotoCount = try values.decode(Int?.self, forKey: .expectedPhotoCount)
    confirmedPhotoCount = try values.decode(Int.self, forKey: .confirmedPhotoCount)
    videoConfirmed = try values.decode(Bool.self, forKey: .videoConfirmed)
    recognitionId = try values.decode(UUID?.self, forKey: .recognitionId)
  }
}
