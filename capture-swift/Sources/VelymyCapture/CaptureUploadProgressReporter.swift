import Foundation

final class CaptureUploadProgressReporter: @unchecked Sendable {
  private let lock = NSLock()
  private let totalBytes: Int64
  private let onProgress: @Sendable (CaptureUploadProgress) -> Void
  private var sent: [CaptureUploadProgress.Media: Int64] = [:]
  private var sentBytes: Int64 = 0

  init(media: CaptureMedia, onProgress: @escaping @Sendable (CaptureUploadProgress) -> Void) {
    totalBytes = media.files.reduce(0) { total, file in total + min(Int64(file.sizeBytes), Int64.max - total) }
    self.onProgress = onProgress
  }

  func report(_ progress: CaptureUploadProgress) {
    lock.withLock {
      let previous = sent[progress.media, default: 0]
      guard progress.uploadedBytes > previous else { return }
      sent[progress.media] = progress.uploadedBytes
      sentBytes += min(progress.uploadedBytes - previous, totalBytes - sentBytes)
      var overall = progress
      overall.overallUploadedBytes = sentBytes
      overall.overallTotalBytes = totalBytes
      onProgress(overall)
    }
  }
}
