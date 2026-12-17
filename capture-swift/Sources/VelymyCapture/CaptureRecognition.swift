import Foundation

public enum CaptureRecognitionStatus: String, Codable, Sendable {
  case queued, processing, completed, failed
  case partiallyCompleted = "partially_completed"

  public var isTerminal: Bool { self != .queued && self != .processing }
}

public struct CaptureSubmission: Decodable, Sendable {
  public let recognitionId: UUID
  public let status: CaptureRecognitionStatus
}

public struct CaptureRecognition: Codable, Sendable {
  public let id: UUID
  public let externalReference: String?
  public let externalUserId: String?
  public let version: Int
  public let durationMs: Int?
  public let createdAt: Date
  public let status: CaptureRecognitionStatus
  public let result: CaptureRecognitionOutput?
  public let finishedAt: Date?
  public let processing: CaptureRecognitionProcessing?
  public let preview: [CaptureProductPreview]?

  private enum CodingKeys: String, CodingKey {
    case id, externalReference, externalUserId, version, durationMs, createdAt, status
    case result, finishedAt, processing, preview
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    externalReference = try values.decode(String?.self, forKey: .externalReference)
    externalUserId = try values.decode(String?.self, forKey: .externalUserId)
    version = try values.decode(Int.self, forKey: .version)
    durationMs = try values.decode(Int?.self, forKey: .durationMs)
    createdAt = try values.decode(Date.self, forKey: .createdAt)
    status = try values.decode(CaptureRecognitionStatus.self, forKey: .status)
    result = try values.decode(CaptureRecognitionOutput?.self, forKey: .result)
    finishedAt = try values.decode(Date?.self, forKey: .finishedAt)
    processing = try? values.decode(CaptureRecognitionProcessing.self, forKey: .processing)
    preview = status.isTerminal ? nil : try? values.decode([CaptureProductPreview].self, forKey: .preview)
    guard version > 0, (durationMs ?? 0) >= 0,
          (result != nil) == status.isTerminal, (finishedAt != nil) == status.isTerminal else {
      throw CaptureError.invalidResponse
    }
  }

  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(id, forKey: .id)
    try values.encode(externalReference, forKey: .externalReference)
    try values.encode(externalUserId, forKey: .externalUserId)
    try values.encode(version, forKey: .version)
    try values.encode(durationMs, forKey: .durationMs)
    try values.encode(createdAt, forKey: .createdAt)
    try values.encode(status, forKey: .status)
    try values.encode(result, forKey: .result)
    try values.encode(finishedAt, forKey: .finishedAt)
    try values.encodeIfPresent(processing, forKey: .processing)
    try values.encodeIfPresent(preview, forKey: .preview)
  }
}

public struct CaptureRecognitionProcessing: Codable, Equatable, Sendable {
  public struct Step: Codable, Equatable, Sendable {
    public let stage: Stage
    public let status: Status
  }

  public enum Stage: String, Codable, Sendable {
    case queued, completed, failed
    case processingVideo = "processing_video"
    case findingProducts = "finding_products"
    case scoringImages = "scoring_images"
    case recognizingProducts = "recognizing_products"
    case selectingImages = "selecting_images"
    case generatingImages = "generating_images"
    case preparingResults = "preparing_results"
  }

  public enum Status: String, Codable, Sendable {
    case pending, active, completed, failed, skipped
  }

  public let stage: Stage
  public let steps: [Step]
}

public struct CaptureProductPreview: Codable, Equatable, Sendable {
  public enum TitleStatus: String, Codable, Sendable { case pending, provisional, ready }
  public enum PhotoState: String, Codable, Sendable { case pending, preview, selected, ready }

  public struct Photo: Codable, Equatable, Sendable {
    public let readUrl: URL
    public let expiresAt: Date

    private enum CodingKeys: String, CodingKey { case readUrl, expiresAt }

    public init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      readUrl = try CaptureWire.httpURL(values.decode(URL.self, forKey: .readUrl))
      expiresAt = try values.decode(Date.self, forKey: .expiresAt)
    }
  }

  public let productId: UUID
  public let title: String?
  public let titleStatus: TitleStatus
  public let photoState: PhotoState
  public let photos: [Photo]
}

public struct CaptureRecognitionOutput: Codable, Sendable {
  public struct Failure: Codable, Sendable {
    public enum Code: String, Codable, Sendable {
      case productNotFound = "PRODUCT_NOT_FOUND"
      case recognitionFailed = "RECOGNITION_FAILED"
    }
    public let code: Code
  }

  public let products: [CaptureProductResult]
  public let error: Failure?
}
