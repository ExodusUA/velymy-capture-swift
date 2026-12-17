@preconcurrency import AVFoundation
import SwiftUI
import UIKit

/// The live preview for the active Capture SDK camera.
@MainActor
struct CaptureCameraPreview: View {
  private let layer: AVCaptureVideoPreviewLayer

  init(layer: AVCaptureVideoPreviewLayer) { self.layer = layer }

  var body: some View {
    NativeCameraPreview(layer: layer).accessibilityHidden(true)
  }
}

private struct NativeCameraPreview: UIViewRepresentable {
  let layer: AVCaptureVideoPreviewLayer

  func makeUIView(context: Context) -> PreviewSurface {
    let view = PreviewSurface()
    view.attach(layer)
    return view
  }

  func updateUIView(_ view: PreviewSurface, context: Context) { view.attach(layer) }
  static func dismantleUIView(_ view: PreviewSurface, coordinator: ()) { view.attach(nil) }
}

private final class PreviewSurface: UIView {
  private var preview: AVCaptureVideoPreviewLayer?

  func attach(_ next: AVCaptureVideoPreviewLayer?) {
    guard preview !== next else { return }
    if preview?.superlayer === layer { preview?.removeFromSuperlayer() }
    preview = next
    if let next { layer.addSublayer(next) }
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let preview, preview.superlayer === layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.frame = bounds
    CATransaction.commit()
  }
}
