@preconcurrency import AVFoundation
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

enum CapturePickedVideo: Transferable, Sendable {
  enum ImportError: Error { case invalidVideo, tooLarge, tooLong }
  private static let maximumBytes = 50_000_000
  case file(URL)
  case tooLarge

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .movie) { received in
      let fileExtension = received.file.pathExtension.lowercased()
      guard try CaptureUploadFile.fileSize(at: received.file) <= maximumBytes else { return Self.tooLarge }
      guard ["mov", "mp4"].contains(fileExtension) else { throw ImportError.invalidVideo }
      let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
      try FileManager.default.copyItem(at: received.file, to: copy)
      return Self.file(copy)
    }
  }

  static func media(from url: URL, in directory: URL, maxDuration: Int) async throws -> CaptureMedia {
    let size = try CaptureUploadFile.fileSize(at: url)
    guard size <= maximumBytes else { throw ImportError.tooLarge }
    let duration = try await AVURLAsset(url: url).load(.duration).seconds
    guard duration.isFinite, duration > 0 else { throw ImportError.invalidVideo }
    guard duration <= Double(maxDuration) else { throw ImportError.tooLong }
    try Task.checkCancellation()
    let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(url.pathExtension)
    try FileManager.default.copyItem(at: url, to: destination)
    let contentType = url.pathExtension == "mp4" ? "video/mp4" : "video/quicktime"
    return CaptureMedia(video: try CaptureUploadFile(url: destination, contentType: contentType, sizeBytes: size))
  }
}
