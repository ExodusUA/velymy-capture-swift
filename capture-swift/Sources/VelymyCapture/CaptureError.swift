import Foundation

public enum CaptureRecovery: String, Encodable, Sendable {
  case none, retry
  case refreshCredentials = "refresh_credentials"
  case refreshUploadURL = "refresh_upload_url"
  case newSession = "new_session"
}

public enum CaptureError: LocalizedError, Sendable {
  case invalidConfiguration
  case unsupportedAPIVersion
  case invalidResponse
  case localMediaUnavailable
  case localDraftUnavailable
  case sessionExpired
  case sessionClosed
  case credentialsUnavailable
  case operationInProgress
  case mediaAlreadyAssigned
  case sessionNotReady
  case network
  case uploadFailed(status: Int?)
  case uploadURLExpired
  case recognitionTimeout
  case api(code: String?, status: Int, recovery: CaptureRecovery, retryAfter: TimeInterval?)

  public var recovery: CaptureRecovery {
    switch self {
    case .sessionExpired, .sessionClosed, .mediaAlreadyAssigned: return .newSession
    case .network, .credentialsUnavailable, .recognitionTimeout: return .retry
    case .uploadFailed(let status):
      guard let status else { return .retry }
      return status == 429 || (500...599).contains(status) ? .retry : .none
    case .uploadURLExpired: return .refreshUploadURL
    case .api(_, _, let recovery, _): return recovery
    default: return .none
    }
  }

  public var errorDescription: String? {
    switch self {
    case .invalidConfiguration: return "Invalid Capture SDK configuration or media."
    case .unsupportedAPIVersion: return "The Capture SDK API version is unsupported."
    case .invalidResponse: return "The Capture SDK API returned an invalid response."
    case .localMediaUnavailable: return "The local media file is unavailable or its size has changed."
    case .localDraftUnavailable: return "The local capture draft could not be saved or restored."
    case .sessionExpired: return "The capture session has expired."
    case .sessionClosed: return "The capture session is closed for uploads."
    case .credentialsUnavailable: return "The partner backend could not refresh capture credentials."
    case .operationInProgress: return "A submission is in progress for this capture session."
    case .mediaAlreadyAssigned: return "This capture session already has a different set of media."
    case .sessionNotReady: return "The capture session is not ready for this operation."
    case .network: return "The Capture SDK API could not be reached."
    case .uploadFailed: return "The media upload could not be completed."
    case .uploadURLExpired: return "The media upload URL has expired."
    case .recognitionTimeout: return "Timed out waiting for recognition."
    case .api: return "The Capture SDK API rejected the request."
    }
  }

  var requiresSubmitReconciliation: Bool {
    switch self {
    case .network, .invalidResponse: return true
    case .api(_, let status, _, _): return (500...599).contains(status)
    default: return false
    }
  }

  var retryAfter: TimeInterval? {
    if case .api(_, _, _, let delay) = self { return delay }
    return nil
  }
}
