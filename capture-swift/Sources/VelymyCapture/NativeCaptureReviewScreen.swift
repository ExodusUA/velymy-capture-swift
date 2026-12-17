@preconcurrency import AVKit
import SwiftUI

struct NativeCaptureReviewScreen: View {
  @Environment(\.captureLocalization) private var captureText
  let videoURL: URL
  let close: () -> Void
  let retake: () -> Void
  let confirm: () -> Void
  var recordNext: (() -> Void)?
  var queue: CaptureTaskQueue?
  let tasks: () -> Void
  @Environment(\.scenePhase) private var scenePhase
  @State private var player: AVPlayer?
  @State private var failed = false
  @State private var ready = false
  @State private var statusObservation: NSKeyValueObservation?

  var body: some View {
    VStack(spacing: 0) {
      NativeCaptureHeader(title: "capture.review", actionWidth: recordNext == nil ? 44 : 88, close: {
        player?.pause()
        close()
      }) {
        if recordNext != nil, let queue { NativeCaptureTasksButton(queue: queue, dark: true) { player?.pause(); tasks() } }
      } trailing: {
        NativeCaptureIconButton(.video, label: "capture.retake", style: .framed) {
          player?.pause()
          retake()
        }
        .overlay(alignment: .bottomTrailing) {
          NativeCaptureIcon(glyph: .retry, size: 12, color: NativeCaptureStyle.primary)
            .frame(width: 16, height: 16)
            .background(NativeCaptureStyle.primaryTint, in: Circle())
            .offset(x: -3, y: -3)
            .allowsHitTesting(false)
        }
      }
      GeometryReader { viewport in
        ScrollView {
          NativeCaptureCard(padding: 10) {
            ZStack {
              NativeCaptureStyle.panel
              if let player {
                VideoPlayer(player: player)
              }
              if failed {
                Text(captureText("capture.review.unavailable"))
                  .foregroundStyle(.white)
                  .multilineTextAlignment(.center)
                  .font(.system(size: 15))
                  .padding(24)
              } else if !ready {
                ProgressView()
                  .tint(.white)
                  .accessibilityLabel(captureText("capture.review"))
              }
            }
            .frame(minHeight: max(190, viewport.size.height - 24))
            .clipShape(RoundedRectangle(cornerRadius: 16))
          }
          .padding(.horizontal, 20)
          .padding(.top, 4)
        }
      }
      VStack(spacing: 6) {
        NativeCapturePrimaryButton(title: "capture.confirm", trailing: .arrow) {
          player?.pause()
          confirm()
        }
        .disabled(!ready || failed)
        if let recordNext {
          NativeCapturePrimaryButton(title: "capture.recognizeNext", outline: true, leading: .video) {
            player?.pause()
            recordNext()
          }
          .disabled(!ready || failed)
        }
      }
      .frame(maxWidth: 600)
      .padding(.horizontal, 20)
      .padding(.top, 6)
    }
    .background(NativeCaptureStyle.canvas.ignoresSafeArea())
    .preferredColorScheme(.light)
    .task(id: videoURL) {
      statusObservation = nil
      player = nil
      failed = false
      ready = false
      let asset = AVURLAsset(url: videoURL)
      do {
        let playable = try await asset.load(.isPlayable)
        try Task.checkCancellation()
        if playable {
          let item = AVPlayerItem(asset: asset)
          let reviewPlayer = AVPlayer(playerItem: item)
          player = reviewPlayer
          statusObservation = item.observe(\.status, options: [.initial, .new]) { item, _ in
            let status = item.status
            Task { @MainActor in
              guard player?.currentItem === item else { return }
              ready = status == .readyToPlay
              failed = status == .failed
            }
          }
        } else {
          failed = true
        }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
    .onChange(of: scenePhase) { phase in
      if phase != .active { player?.pause() }
    }
    .onDisappear { player?.pause(); statusObservation = nil }
  }
}
