import Foundation

final class CaptureHTTP: Sendable {
  private let baseURL: URL
  private let credentials: CaptureCredentialStore
  private let session: URLSession
  private let sessionId: UUID

  init(baseURL: URL, sessionId: UUID, credentials: CaptureCredentialStore) {
    self.baseURL = baseURL
    self.credentials = credentials
    self.sessionId = sessionId
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.urlCache = nil
    configuration.timeoutIntervalForResource = 120
    session = URLSession(configuration: configuration, delegate: CaptureTransferDelegate(), delegateQueue: nil)
  }

  deinit { session.invalidateAndCancel() }

  func get<Response: Decodable>(_ path: String, as response: Response.Type) async throws -> Response {
    try await request(path, method: "GET", body: nil, retry: true, as: response)
  }

  func post<Response: Decodable>(_ path: String, retry: Bool = true,
                                 as response: Response.Type) async throws -> Response {
    try await request(path, method: "POST", body: nil, retry: retry, as: response)
  }

  func post<Body: Encodable & Sendable, Response: Decodable>(_ path: String, body: Body,
                                                  as response: Response.Type) async throws -> Response {
    try await request(path, method: "POST", body: JSONEncoder().encode(body), retry: true, as: response)
  }

  private func request<Response: Decodable>(_ path: String, method: String, body: Data?, retry: Bool,
                                            as response: Response.Type) async throws -> Response {
    let timing = CaptureUploadTiming.api(sessionId: sessionId, path: path)
    var succeeded = false
    var status: Int?
    defer { timing?.finish(succeeded, status: status) }
    var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: 30)
    request.httpMethod = method
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    var rejectedToken: String?
    var attempt = 0
    while true {
      status = nil
      let token = try await credentials.token(replacing: rejectedToken)
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      do {
        let (data, responseStatus) = try await send(request)
        status = responseStatus
        let decoded = try CaptureWire.decode(response, from: data)
        succeeded = true
        return decoded
      } catch let error as CaptureError {
        if case .api(_, let responseStatus, _, _) = error { status = responseStatus }
        if case .api(_, 401, .refreshCredentials, _) = error, rejectedToken == nil {
          rejectedToken = token
          continue
        }
        guard retry else { throw error }
        try await CaptureWire.pauseBeforeRetry(error, attempt: attempt, timing: timing?.retry(attempt + 1))
        attempt += 1
      }
    }
  }

  private func send(_ request: URLRequest) async throws -> (Data, Int) {
    try Task.checkCancellation()
    let (data, response): (Data, URLResponse)
    do { (data, response) = try await session.data(for: request) }
    catch {
      try Task.checkCancellation()
      throw CaptureError.network
    }
    try Task.checkCancellation()
    guard let http = response as? HTTPURLResponse else { throw CaptureError.invalidResponse }
    guard (200..<300).contains(http.statusCode) else { throw CaptureWire.apiError(from: data, response: http) }
    return (data, http.statusCode)
  }

  func upload(_ file: CaptureUploadFile, to target: URL, writeOnce: Bool, attempt: Int,
              media: CaptureUploadProgress.Media, preupload: Bool = false,
              onProgress: (@Sendable (CaptureUploadProgress) -> Void)?) async throws {
    let photoId: String?
    if case .photo(let id) = media { photoId = id.wireValue } else { photoId = nil }
    let stage = preupload ? "photo_preupload_put" : photoId == nil ? "video_put" : "photo_put"
    let timing = CaptureUploadTiming(sessionId: sessionId, stage: stage,
                                     photoId: photoId, bytes: file.sizeBytes, attempt: attempt)
    var succeeded = false
    var status: Int?
    defer { timing.finish(succeeded, status: status) }
    try Task.checkCancellation()
    try file.verifySource()
    var request = URLRequest(url: target, timeoutInterval: 120)
    request.httpMethod = "PUT"
    request.httpShouldHandleCookies = false
    request.setValue(file.contentType, forHTTPHeaderField: "Content-Type")
    request.setValue(String(file.sizeBytes), forHTTPHeaderField: "Content-Length")
    if writeOnce { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
    let delegate = CaptureTransferDelegate(media: media, totalBytes: Int64(file.sizeBytes), onProgress: onProgress)
    let response: URLResponse
    do { (_, response) = try await session.upload(for: request, fromFile: file.url, delegate: delegate) }
    catch {
      try Task.checkCancellation()
      try file.verifySource()
      throw CaptureError.uploadFailed(status: nil)
    }
    try Task.checkCancellation()
    status = (response as? HTTPURLResponse)?.statusCode
    guard let status, (200..<300).contains(status) || (writeOnce && status == 412) else { throw CaptureError.uploadFailed(status: status) }
    succeeded = true
  }
}

private final class CaptureTransferDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  private let media: CaptureUploadProgress.Media
  private let totalBytes: Int64
  private let onProgress: (@Sendable (CaptureUploadProgress) -> Void)?

  init(media: CaptureUploadProgress.Media = .video, totalBytes: Int64 = 0,
       onProgress: (@Sendable (CaptureUploadProgress) -> Void)? = nil) {
    self.media = media
    self.totalBytes = totalBytes
    self.onProgress = onProgress
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
    completionHandler(nil)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                  totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
    guard (0...totalBytes).contains(totalBytesSent) else { return }
    onProgress?(CaptureUploadProgress(media: media, uploadedBytes: totalBytesSent, totalBytes: totalBytes))
  }
}
