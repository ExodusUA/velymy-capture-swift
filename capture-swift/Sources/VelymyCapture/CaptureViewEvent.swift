import Foundation

public struct CaptureViewEvent: Encodable, Sendable {
  public enum Kind: String, Encodable, Sendable { case progress, submitted, completed, cancelled, error, dismissed }
  public enum Stage: String, Encodable, Sendable {
    case connecting, preparing, ready, capturing, saving, reviewing, uploading, queued, recognizing
  }

  public let type: Kind
  public let sessionId: String?
  public let recognitionId: String?
  public let stage: Stage?
  public let uploadedBytes: Int64?
  public let totalBytes: Int64?
  public let status: CaptureRecognitionStatus?
  public let processing: CaptureRecognitionProcessing?
  public let preview: [CaptureProductPreview]?
  public let recognition: CaptureRecognition?
  public let code: String?
  public let recovery: CaptureRecovery?
  public let retryAfterMs: Int64?
  public let reason: String?
  public let serverProcessingCancelled: Bool?

  public init(_ type: Kind, sessionId: UUID? = nil, recognitionId: UUID? = nil, stage: Stage? = nil,
              upload: CaptureUploadProgress? = nil, status: CaptureRecognitionStatus? = nil,
              update: CaptureRecognition? = nil, code: String? = nil, recovery: CaptureRecovery? = nil,
              retryAfterMs: Int64? = nil, reason: String? = nil) {
    self.type = type
    self.sessionId = sessionId?.wireValue
    self.recognitionId = (recognitionId ?? update?.id)?.wireValue
    self.stage = stage
    uploadedBytes = upload.map { $0.overallUploadedBytes ?? $0.uploadedBytes }
    totalBytes = upload.map { $0.overallTotalBytes ?? $0.totalBytes }
    self.status = status ?? update?.status
    processing = update?.processing
    preview = update?.preview
    recognition = type == .completed ? update : nil
    self.code = code
    self.recovery = recovery
    self.retryAfterMs = retryAfterMs
    self.reason = reason
    serverProcessingCancelled = type == .cancelled ? false : nil
  }

  /// JSON payload for mobile framework bridges.
  public func json() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return try encoder.encode(self)
  }

  func matchesProgress(_ other: Self?) -> Bool {
    guard let other else { return false }
    return sessionId == other.sessionId && recognitionId == other.recognitionId && stage == other.stage &&
      uploadedBytes == other.uploadedBytes && totalBytes == other.totalBytes && status == other.status &&
      processing == other.processing && preview == other.preview
  }
}

extension CaptureError {
  public var eventCode: String {
    switch self {
    case .invalidConfiguration: return "INVALID_CONFIGURATION"
    case .unsupportedAPIVersion: return "UNSUPPORTED_API_VERSION"
    case .invalidResponse: return "INVALID_RESPONSE"
    case .localMediaUnavailable, .localDraftUnavailable: return "LOCAL_MEDIA_UNAVAILABLE"
    case .sessionExpired: return "SESSION_EXPIRED"
    case .sessionClosed: return "SESSION_CLOSED"
    case .credentialsUnavailable: return "CREDENTIALS_EXPIRED"
    case .operationInProgress, .sessionNotReady: return "SESSION_NOT_READY"
    case .mediaAlreadyAssigned: return "MANIFEST_CONFLICT"
    case .network: return "NETWORK_ERROR"
    case .uploadFailed: return "UPLOAD_FAILED"
    case .uploadURLExpired: return "UPLOAD_URL_EXPIRED"
    case .recognitionTimeout: return "RECOGNITION_TIMEOUT"
    case .api(let code, _, _, _):
      switch code {
      case "SDK_TOKEN_INVALID", "SDK_TOKEN_EXPIRED": return "CREDENTIALS_EXPIRED"
      case "API_KEY_INVALID", "API_KEY_SCOPE_MISSING", "SESSION_NOT_FOUND", "UNAUTHORIZED", "FORBIDDEN": return "ACCESS_DENIED"
      case "SESSION_EXPIRED", "SESSION_CLOSED", "ENVIRONMENT_UNAVAILABLE", "SESSION_NOT_READY", "MEDIA_UNAVAILABLE":
        return code ?? "UNKNOWN_ERROR"
      case "MANIFEST_CONFLICT", "UPLOAD_METADATA_CONFLICT": return "MANIFEST_CONFLICT"
      case "UPLOAD_CHANGED", "UPLOAD_INVALID", "UPLOAD_TOO_LARGE", "PHOTO_NOT_FOUND", "CAPTURE_LIMIT_EXCEEDED": return "UPLOAD_FAILED"
      case "INTEGRATION_RATE_LIMIT", "OPEN_SESSION_LIMIT", "CONCURRENCY_LIMIT": return "RATE_LIMITED"
      case "MONTHLY_QUOTA_EXCEEDED", "DAILY_QUOTA_EXCEEDED", "INSUFFICIENT_BALANCE": return "QUOTA_EXCEEDED"
      case "SERVICE_UNAVAILABLE": return "NETWORK_ERROR"
      case "IDEMPOTENCY_CONFLICT", "INVALID_REQUEST": return "INVALID_CONFIGURATION"
      default: return "UNKNOWN_ERROR"
      }
    }
  }
}
