import Foundation
import OSLog

struct CaptureUploadTiming: Sendable {
  private static let logger = Logger(subsystem: "io.velymy.capture", category: "upload")
  private let start = ContinuousClock.now
  let sessionId: UUID
  let stage: String
  var photoId: String? = nil
  var bytes: Int? = nil
  var photoCount: Int? = nil
  var attempt: Int? = nil

  func retry(_ attempt: Int) -> Self {
    Self(sessionId: sessionId, stage: "\(stage)_retry", photoId: photoId, attempt: attempt)
  }

  static func api(sessionId: UUID, path: String) -> Self? {
    switch path {
    case "session", "manifest", "finish", "submit": return Self(sessionId: sessionId, stage: path)
    case "video/upload": return Self(sessionId: sessionId, stage: "video_target")
    case "video/confirm": return Self(sessionId: sessionId, stage: "video_confirm")
    default:
      let parts = path.split(separator: "/")
      guard parts.count == 3, parts[0] == "photos", let id = UUID(uuidString: String(parts[1])) else { return nil }
      let stage: String
      switch parts[2] {
      case "upload": stage = "photo_target"
      case "confirm": stage = "photo_confirm"
      case "preupload": stage = "photo_preupload_target"
      default: return nil
      }
      return Self(sessionId: sessionId, stage: stage, photoId: id.wireValue)
    }
  }

  func finish(_ succeeded: Bool, status: Int? = nil) {
    let elapsed = start.duration(to: .now).components
    let durationMs = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    var fields = ["component=swift", "sessionId=\(sessionId.wireValue)", "stage=\(stage)",
                  "durationMs=\(durationMs)", "outcome=\(succeeded ? "ok" : Task.isCancelled ? "cancelled" : "error")"]
    if let photoId { fields.append("photoId=\(photoId)") }
    if let bytes { fields.append("bytes=\(bytes)") }
    if let photoCount { fields.append("photoCount=\(photoCount)") }
    if let attempt { fields.append("attempt=\(attempt)") }
    if let status { fields.append("status=\(status)") }
    Self.logger.notice("capture_upload_timing \(fields.joined(separator: " "), privacy: .public)")
  }
}
