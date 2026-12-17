import Foundation

actor CaptureDraftDisk {
  static let shared = CaptureDraftDisk()

  private let files = FileManager.default
  private var active: [CaptureDraftScope: UUID] = [:]
  private let protection: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]

  func acquire(scope: CaptureDraftScope) throws -> CaptureDraftLease {
    guard active[scope] == nil else { throw CaptureError.operationInProgress }
    let id = UUID()
    active[scope] = id
    _ = try? pending(owner: scope.owner)
    return CaptureDraftLease(scope: scope, id: id)
  }

  func release(_ lease: CaptureDraftLease) {
    guard active[lease.scope] == lease.id else { return }
    defer { active.removeValue(forKey: lease.scope) }
    // An interrupted take without a committed manifest is safe to discard.
    guard let paths = try? paths(for: lease.scope), !exists(paths.workingManifest) else { return }
    try? removeIfPresent(paths.working)
  }

  func workingDirectory(_ lease: CaptureDraftLease) throws -> URL {
    let paths = try paths(for: require(lease))
    guard !exists(paths.take), !exists(paths.workingManifest), !exists(paths.receipt) else {
      throw CaptureError.localDraftUnavailable
    }
    try removeIfPresent(paths.working)
    var root = try rootDirectory()
    try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: protection)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try root.setResourceValues(values)
    try files.createDirectory(at: paths.working, withIntermediateDirectories: true, attributes: protection)
    return paths.working
  }

  func seal(_ media: CaptureMedia, session: CaptureSession, lease: CaptureDraftLease) throws -> CaptureMedia {
    let scope = try require(lease)
    let paths = try paths(for: scope)
    let record = CaptureDraftRecord(session: session, media: media)
    guard record.matches(scope), !exists(paths.take) else { throw CaptureError.localDraftUnavailable }
    let original = try record.media(in: paths.working)
    let destination = try record.media(in: paths.take)
    // The camera may report a URL with a different equivalent representation of the sandbox's real path.
    guard original.files.map(\.url.standardizedFileURL.path) == media.files.map(\.url.standardizedFileURL.path) else {
      throw CaptureError.localDraftUnavailable
    }
    for file in original.files {
      try file.verifySource()
      try files.setAttributes(protection, ofItemAtPath: file.url.path)
    }
    try write(record, to: paths.workingManifest)
    try files.moveItem(at: paths.working, to: paths.take)
    return destination
  }

  func restore(_ lease: CaptureDraftLease) throws -> (media: CaptureMedia, isApproved: Bool)? {
    let scope = try require(lease)
    let paths = try paths(for: scope)
    guard !exists(paths.receipt) else { throw CaptureError.sessionNotReady }
    guard let record = try recoverRecord(scope, paths: paths) else { return nil }
    guard record.expiresAt > Date() else {
      try removeIfPresent(paths.session)
      throw CaptureError.sessionExpired
    }
    let media = try record.media(in: paths.take)
    try media.files.forEach { try $0.verifySource() }
    return (media, record.isApproved)
  }

  func approve(_ lease: CaptureDraftLease) throws {
    let scope = try require(lease)
    let paths = try paths(for: scope)
    var record = try read(scope, from: paths.takeManifest)
    if record.isApproved { return }
    record.isApproved = true
    try write(record, to: paths.takeManifest)
  }

  func approvedDraft(_ lease: CaptureDraftLease) throws -> CapturePendingDraft {
    let scope = try require(lease)
    let paths = try paths(for: scope)
    let record = try read(scope, from: paths.takeManifest)
    guard record.isApproved else { throw CaptureError.sessionNotReady }
    return record.summary
  }

  func retake(_ lease: CaptureDraftLease) throws {
    let scope = try require(lease)
    let paths = try paths(for: scope)
    if exists(paths.takeManifest), try read(scope, from: paths.takeManifest).isApproved {
      throw CaptureError.mediaAlreadyAssigned
    }
    try removeIfPresent(paths.session)
  }

  func consume(_ lease: CaptureDraftLease) {
    guard let scope = try? require(lease), let paths = try? paths(for: scope) else { return }
    try? removeIfPresent(paths.session)
  }

  func markAccepted(_ receipt: CaptureDraftReceipt, lease: CaptureDraftLease) throws {
    let scope = try require(lease)
    guard receipt.matches(scope) else { throw CaptureError.localDraftUnavailable }
    let paths = try paths(for: scope)
    try files.createDirectory(at: paths.session, withIntermediateDirectories: true, attributes: protection)
    try write(receipt, to: paths.receipt)
    // Keep the receipt if cleanup is interrupted, so reopening still observes the accepted job.
    try? removeIfPresent(paths.take)
    try? removeIfPresent(paths.working)
  }

  func pending(owner: String) throws -> [CapturePendingDraft] {
    let directory = try rootDirectory().appending(path: owner, directoryHint: .isDirectory)
    let now = Date()
    var drafts: [CapturePendingDraft] = []
    for environment in try children(of: directory) {
      guard let environmentId = UUID(uuidString: environment.lastPathComponent) else { continue }
      for session in try children(of: environment) {
        guard let sessionId = UUID(uuidString: session.lastPathComponent) else { continue }
        let scope = CaptureDraftScope(owner: owner, environmentId: environmentId, sessionId: sessionId)
        guard active[scope] == nil else { continue }
        let paths = try paths(for: scope)
        if (try? completed(scope, paths: paths)) != nil {
          try? removeIfPresent(paths.take)
          try? removeIfPresent(paths.working)
          continue
        }
        // Only clean inactive sessions. A corrupt or temporarily unreadable draft can still be discarded explicitly.
        do {
          if let draft = try summary(scope, paths: paths), draft.expiresAt > now {
            drafts.append(draft)
          } else {
            try? removeIfPresent(paths.session)
          }
        } catch { continue }
      }
    }
    return drafts.sorted { $0.expiresAt < $1.expiresAt }
  }

  func saveCompleted(_ result: CaptureRecognition, lease: CaptureDraftLease) throws {
    let scope = try require(lease)
    guard result.id == scope.sessionId, result.status.isTerminal, result.preview == nil else {
      throw CaptureError.invalidResponse
    }
    let paths = try paths(for: scope)
    try files.createDirectory(at: paths.session, withIntermediateDirectories: true, attributes: protection)
    try write(result, to: paths.result)
    try? removeIfPresent(paths.take)
    try? removeIfPresent(paths.working)
  }

  func completed(owner: String) throws -> [CaptureTaskHistory] {
    let directory = try rootDirectory().appending(path: owner, directoryHint: .isDirectory)
    var history: [CaptureTaskHistory] = []
    for environment in try children(of: directory) {
      guard let environmentId = UUID(uuidString: environment.lastPathComponent) else { continue }
      for session in try children(of: environment) {
        guard let sessionId = UUID(uuidString: session.lastPathComponent) else { continue }
        let scope = CaptureDraftScope(owner: owner, environmentId: environmentId, sessionId: sessionId)
        let paths = try paths(for: scope)
        if let result = try? completed(scope, paths: paths) {
          history.append(CaptureTaskHistory(environmentId: environmentId, result: result))
        }
      }
    }
    return history
  }

  private func completed(_ scope: CaptureDraftScope, paths: Paths) throws -> CaptureRecognition? {
    guard exists(paths.result) else { return nil }
    let result = try JSONDecoder().decode(CaptureRecognition.self, from: Data(contentsOf: paths.result))
    guard result.id == scope.sessionId, result.status.isTerminal else { throw CaptureError.invalidResponse }
    return result
  }

  func discard(scope: CaptureDraftScope) throws {
    guard active[scope] == nil else { throw CaptureError.operationInProgress }
    try removeIfPresent(paths(for: scope).session)
  }

  func discardAll(owner: String) throws {
    guard !active.keys.contains(where: { $0.owner == owner }) else { throw CaptureError.operationInProgress }
    try removeIfPresent(rootDirectory().appending(path: owner, directoryHint: .isDirectory))
  }

  private func recoverRecord(_ scope: CaptureDraftScope, paths: Paths) throws -> CaptureDraftRecord? {
    if exists(paths.take) { return try read(scope, from: paths.takeManifest) }
    if exists(paths.workingManifest) {
      let record = try read(scope, from: paths.workingManifest)
      let media = try record.media(in: paths.working)
      try media.files.forEach { try $0.verifySource() }
      try files.moveItem(at: paths.working, to: paths.take)
      return record
    }
    return nil
  }

  private func summary(_ scope: CaptureDraftScope, paths: Paths) throws -> CapturePendingDraft? {
    if exists(paths.receipt) {
      let receipt = try JSONDecoder().decode(CaptureDraftReceipt.self, from: Data(contentsOf: paths.receipt))
      guard receipt.matches(scope) else { throw CaptureError.localDraftUnavailable }
      try? removeIfPresent(paths.take)
      try? removeIfPresent(paths.working)
      return receipt.summary
    }
    return try recoverRecord(scope, paths: paths)?.summary
  }

  private func read(_ scope: CaptureDraftScope, from manifest: URL) throws -> CaptureDraftRecord {
    let record = try JSONDecoder().decode(CaptureDraftRecord.self, from: Data(contentsOf: manifest))
    guard record.matches(scope) else { throw CaptureError.localDraftUnavailable }
    return record
  }

  private func write<Record: Encodable>(_ record: Record, to manifest: URL) throws {
    try JSONEncoder().encode(record).write(to: manifest, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  private struct Paths {
    let session: URL
    var working: URL { session.appending(path: "working", directoryHint: .isDirectory) }
    var take: URL { session.appending(path: "take", directoryHint: .isDirectory) }
    var workingManifest: URL { working.appending(path: "manifest.json") }
    var takeManifest: URL { take.appending(path: "manifest.json") }
    var receipt: URL { session.appending(path: "accepted.json") }
    var result: URL { session.appending(path: "result.json") }
  }

  private func paths(for scope: CaptureDraftScope) throws -> Paths {
    let session = try rootDirectory().appending(path: scope.owner, directoryHint: .isDirectory)
      .appending(path: scope.environmentId.wireValue, directoryHint: .isDirectory)
      .appending(path: scope.sessionId.wireValue, directoryHint: .isDirectory)
    return Paths(session: session)
  }

  private func rootDirectory() throws -> URL {
    guard let applicationSupport = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      throw CaptureError.localDraftUnavailable
    }
    return applicationSupport.appending(path: "VelymyCaptureDrafts", directoryHint: .isDirectory)
  }

  private func require(_ lease: CaptureDraftLease) throws -> CaptureDraftScope {
    guard active[lease.scope] == lease.id else { throw CaptureError.localDraftUnavailable }
    return lease.scope
  }

  private func children(of directory: URL) throws -> [URL] {
    guard exists(directory) else { return [] }
    return try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
      .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
  }

  private func exists(_ url: URL) -> Bool { files.fileExists(atPath: url.path) }

  private func removeIfPresent(_ url: URL) throws {
    do { try files.removeItem(at: url) }
    catch let error as CocoaError where error.code == .fileNoSuchFile {}
  }
}
