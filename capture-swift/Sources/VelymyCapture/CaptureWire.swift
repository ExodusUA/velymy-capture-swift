import Foundation

extension UUID {
  var wireValue: String { uuidString.lowercased() }
}

enum CaptureWire {
  static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let value = try decoder.singleValueContainer().decode(String.self)
      let format = ISO8601DateFormatter()
      format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
      if let date = format.date(from: value) { return date }
      format.formatOptions = [.withInternetDateTime]
      guard let date = format.date(from: value) else { throw CaptureError.invalidResponse }
      return date
    }
    do { return try decoder.decode(type, from: data) }
    catch { throw CaptureError.invalidResponse }
  }

  static func httpURL(_ url: URL) throws -> URL {
    guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
      throw CaptureError.invalidResponse
    }
    return url
  }

  static func apiError(from data: Data, response: HTTPURLResponse) -> CaptureError {
    let status = response.statusCode
    guard let body = try? decode(APIErrorBody.self, from: data),
          body.statusCode == status, let recovery = recoveryByCode[body.code] else {
      return .api(code: nil, status: status, recovery: .none, retryAfter: nil)
    }
    let delay = recovery == .retry ? retryDelay(body.retryAfterSeconds, header: response.value(forHTTPHeaderField: "Retry-After")) : nil
    return .api(code: body.code, status: status, recovery: recovery, retryAfter: delay)
  }

  static func pauseBeforeRetry(_ error: CaptureError, attempt: Int, timing: CaptureUploadTiming? = nil) async throws {
    guard error.recovery == .retry, attempt < 2 else { throw error }
    let delay = max(error.retryAfter ?? 0, 0.5 * Double(1 << attempt))
    guard delay <= 60 else { throw error }
    var succeeded = false
    defer { timing?.finish(succeeded) }
    try await Task.sleep(for: .seconds(delay))
    succeeded = true
  }

  private struct APIErrorBody: Decodable {
    let statusCode: Int
    let code: String
    let retryAfterSeconds: Int?
  }

  private static func retryDelay(_ seconds: Int?, header: String?) -> TimeInterval? {
    let bodyDelay = seconds.flatMap { $0 >= 0 ? TimeInterval($0) : nil }
    guard let header else { return bodyDelay }
    if let seconds = Int(header), seconds >= 0 { return max(bodyDelay ?? 0, TimeInterval(seconds)) }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
    guard let date = format.date(from: header) else { return bodyDelay }
    return max(bodyDelay ?? 0, date.timeIntervalSinceNow)
  }

  private static let recoveryByCode: [String: CaptureRecovery] = [
    "SDK_TOKEN_INVALID": .refreshCredentials, "SDK_TOKEN_EXPIRED": .refreshCredentials,
    "SESSION_EXPIRED": .newSession, "SESSION_CLOSED": .newSession, "MANIFEST_CONFLICT": .newSession,
    "UPLOAD_METADATA_CONFLICT": .newSession,
    "UPLOAD_CHANGED": .retry, "OPEN_SESSION_LIMIT": .retry, "CONCURRENCY_LIMIT": .retry,
    "INTEGRATION_RATE_LIMIT": .retry, "SERVICE_UNAVAILABLE": .retry,
    "API_KEY_INVALID": CaptureRecovery.none, "API_KEY_SCOPE_MISSING": CaptureRecovery.none,
    "ENVIRONMENT_UNAVAILABLE": CaptureRecovery.none, "SESSION_NOT_FOUND": CaptureRecovery.none,
    "SESSION_NOT_READY": CaptureRecovery.none, "IDEMPOTENCY_CONFLICT": CaptureRecovery.none,
    "UPLOAD_INVALID": CaptureRecovery.none, "UPLOAD_TOO_LARGE": CaptureRecovery.none,
    "PHOTO_NOT_FOUND": CaptureRecovery.none, "MEDIA_UNAVAILABLE": CaptureRecovery.none,
    "CAPTURE_LIMIT_EXCEEDED": CaptureRecovery.none, "MONTHLY_QUOTA_EXCEEDED": CaptureRecovery.none, "DAILY_QUOTA_EXCEEDED": CaptureRecovery.none,
    "INSUFFICIENT_BALANCE": CaptureRecovery.none, "INVALID_REQUEST": CaptureRecovery.none,
    "NOT_FOUND": CaptureRecovery.none, "CONFLICT": CaptureRecovery.none, "UNAUTHORIZED": CaptureRecovery.none,
    "FORBIDDEN": CaptureRecovery.none, "REQUEST_REJECTED": CaptureRecovery.none, "INTERNAL_ERROR": CaptureRecovery.none,
  ]
}
