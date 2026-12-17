import Foundation

@MainActor
final class NativeCapturePhotoPreuploads {
  private let client: CaptureClient
  private var pending: [CapturePhoto] = []
  private var active: [UUID: Task<Void, Never>] = [:]
  private var stopped = false

  init(client: CaptureClient) {
    self.client = client
  }

  func enqueue(_ photo: CapturePhoto) {
    guard !stopped else { return }
    pending.append(photo)
    pump()
  }

  func stop() {
    stopped = true
    pending.removeAll()
    active.values.forEach { $0.cancel() }
  }

  private func pump() {
    while !stopped, active.count < 2, !pending.isEmpty {
      let photo = pending.removeFirst()
      active[photo.clientPhotoId] = Task { [weak self, client] in
        try? await client.preuploadPhoto(photo)
        self?.active.removeValue(forKey: photo.clientPhotoId)
        self?.pump()
      }
    }
  }
}
