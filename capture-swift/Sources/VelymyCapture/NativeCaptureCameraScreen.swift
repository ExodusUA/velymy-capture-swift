import SwiftUI
import AVFoundation

@MainActor
struct NativeCaptureCameraScreen: View {
  @Environment(\.captureLocalization) private var captureText
  @Environment(\.captureBranding) private var branding
  @ObservedObject var flow: NativeCaptureFlow
  let close: () -> Void
  let help: () -> Void
  let tasks: () -> Void
  let chooseVideo: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      NativeCaptureHeader(title: title, camera: true, actionWidth: 88, close: close) {
        if let queue = flow.taskQueue { NativeCaptureTasksButton(queue: queue, action: tasks) }
      } trailing: {
        HStack(spacing: 0) {
          NativeCaptureIconButton(.help, label: "capture.help.title", style: .light, action: help)
            .disabled(!flow.isCameraReady)
          flashMenu
        }
      }
      .background { panel(edge: .top) }
      .zIndex(1)
      viewfinder
      controls
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background { panel(edge: .bottom) }
        .zIndex(1)
    }
    .foregroundStyle(.white)
    .background(NativeCaptureStyle.panel.ignoresSafeArea())
    .preferredColorScheme(.dark)
  }

  private var flashMenu: some View {
    let mode = flow.torchMode
    return Menu {
      if flow.controls?.torchAutoAvailable == true {
        flashOption(.auto, "capture.flashAuto", "bolt")
      }
      flashOption(.on, "capture.flashOn", "bolt.fill")
      flashOption(.off, "capture.flashOff", "bolt.slash")
    } label: {
      Image(systemName: mode == .on ? "bolt.fill" : mode == .auto ? "bolt" : "bolt.slash")
        .font(.system(size: 21, weight: .medium))
        .overlay(alignment: .bottomTrailing) {
          if mode == .auto {
            Text("A").font(.system(size: 10, weight: .bold)).offset(x: 6, y: 1)
          }
        }
        .foregroundStyle(mode == .off ? .white : branding.highlight)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    } primaryAction: {
      flow.changeTorch(flow.torchMode == .on ? .off : .on)
    }
    .accessibilityLabel(captureText("capture.flash"))
    .accessibilityValue(captureText(mode == .auto ? "capture.flashAuto" : mode == .on ? "capture.flashOn" : "capture.flashOff"))
    .disabled(!flow.canChangeTorch)
  }

  private func flashOption(_ mode: AVCaptureDevice.TorchMode, _ title: String, _ symbol: String) -> some View {
    Button { flow.changeTorch(mode) } label: {
      Label(captureText(title), systemImage: flow.torchMode == mode ? "checkmark" : symbol)
    }
  }

  private func panel(edge: VerticalEdge) -> some View {
    ZStack(alignment: edge == .top ? .bottom : .top) {
      if flow.camera != nil {
        Rectangle().fill(.ultraThinMaterial)
        GeometryReader { panel in
          let fadeStart = max(0, 1 - 64 / max(1, panel.size.height))
          LinearGradient(stops: [
            .init(color: NativeCaptureStyle.panel, location: 0),
            .init(color: NativeCaptureStyle.panel, location: fadeStart),
            .init(color: NativeCaptureStyle.panel.opacity(0.60), location: 1),
          ], startPoint: edge == .top ? .top : .bottom, endPoint: edge == .top ? .bottom : .top)
        }
      } else {
        NativeCaptureStyle.panel
      }
      Rectangle().fill(NativeCaptureStyle.edge).frame(height: 1)
    }
    .ignoresSafeArea(edges: edge == .top ? .top : .bottom)
  }

  private var viewfinder: some View {
    GeometryReader { geometry in
      let width = geometry.size.width
      let height = width * 16 / 9
      if let camera = flow.camera {
        ZStack {
          CaptureCameraPreview(layer: camera.preview)
          if flow.mode == .videoWithPhotos, isActive {
            NativeCaptureSubjectFrame(subject: flow.subject)
          }
        }
        .frame(width: width, height: height)
        .clipped()
        .position(x: width / 2, y: geometry.size.height / 2)
      }
      if isActive {
        NativeCaptureFrame()
          .stroke(.white.opacity(0.55), lineWidth: 2)
          .padding(.horizontal, 20)
          .padding(.vertical, 48)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
      } else if let progressMessage {
        HStack(spacing: 8) {
          ProgressView().tint(.white)
          Text(captureText(progressMessage)).font(.system(size: 12))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(minHeight: 100, maxHeight: .infinity)
    .overlay(alignment: .top) {
      if isActive, flow.mode == .videoWithPhotos {
        NativeCaptureSubjectStatus(highlight: branding.highlight, subject: flow.subject).padding(.top, 12)
      }
    }
    .overlay(alignment: .bottom) {
      if isActive, let controls = flow.controls {
        HStack(spacing: 0) {
          zoomButton(String(format: "%.1f×", controls.zoomFactor), label: "capture.zoom.reset", selected: controls.zoom == 0) {
            flow.changeZoom(reset: true)
          }
          zoomButton("+", label: "capture.zoom.in", selected: controls.zoom > 0) { flow.changeZoom(reset: false) }
            .disabled(controls.zoom >= 0.5)
        }
        .background(.black.opacity(0.35), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.20)))
        .disabled(!flow.isCameraReady)
        .padding(.bottom, 12)
      }
    }
  }

  private func zoomButton(_ text: String, label: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(text).font(.system(size: 14, weight: .semibold)).monospacedDigit()
        .frame(minWidth: 48, minHeight: 44)
        .background(selected ? NativeCaptureStyle.control.opacity(0.65) : .clear, in: Capsule())
    }
    .buttonStyle(NativeCapturePressStyle())
    .accessibilityLabel(captureText(label))
  }

  private var controls: some View {
    VStack(spacing: 12) {
      HStack {
        NativeCaptureIconButton(.image, label: "capture.chooseVideo", style: .filled, action: chooseVideo)
          .disabled(!flow.isCameraReady || !flow.canChooseVideo)
        Spacer()
        Button(action: recordingStart == nil ? flow.record : flow.stop) {
          ZStack {
            Circle().strokeBorder(branding.record, lineWidth: 4)
            RoundedRectangle(cornerRadius: recordingStart == nil ? 30 : 8)
              .fill(branding.record)
              .frame(width: recordingStart == nil ? 60 : 28, height: recordingStart == nil ? 60 : 28)
          }
          .frame(width: 76, height: 76)
        }
        .buttonStyle(NativeCapturePressStyle())
        .disabled(!flow.isCameraReady && recordingStart == nil)
        .accessibilityLabel(captureText(recordingStart == nil ? "capture.record" : "capture.stop"))
        Spacer()
        NativeCaptureIconButton(.flip, label: "capture.flip", style: .filled, action: flow.flipCamera)
          .disabled(!flow.isCameraReady)
      }
      .frame(maxWidth: 320)

      VStack(spacing: 4) {
        TimelineView(.periodic(from: .now, by: 1)) { context in
          let elapsed = recordingStart.map { max(0, min(flow.maximumDuration, Int(context.date.timeIntervalSince($0)))) } ?? 0
          let remaining = flow.maximumDuration - elapsed
          let clock = Duration.seconds(remaining).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 2)))
          Text(clock)
            .font(.system(size: 14))
            .monospacedDigit()
            .frame(minHeight: 24)
            .accessibilityLabel(Text(captureText("capture.remainingTime")))
            .accessibilityValue(Text(clock))
        }
        Text(recordingLimits)
          .font(.caption2)
          .multilineTextAlignment(.center)
          .foregroundStyle(.white.opacity(0.72))
      }
    }
  }

  private var recordingLimits: String {
    if let maxProducts = flow.maxProductsPerRecognition {
      return captureText.format("capture.remainingTimeAndItemLimit", maxProducts)
    }
    return captureText("capture.remainingTime")
  }

  private var isActive: Bool {
    switch flow.phase {
    case .camera, .recording: return true
    default: return false
    }
  }

  private var progressMessage: String? {
    switch flow.phase {
    case .connecting: return "capture.connecting"
    case .loading: return "capture.starting"
    case .saving: return "capture.saving"
    default: return nil
    }
  }

  private var recordingStart: Date? {
    if case .recording(let start) = flow.phase { return start }
    return nil
  }

  private var title: String {
    switch flow.phase {
    case .recording: return "capture.recording"
    case .saving: return "capture.saving"
    default: return "capture.record"
    }
  }
}

private struct NativeCaptureFrame: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for x in [rect.minX, rect.maxX] {
      for y in [rect.minY, rect.maxY] {
        let sx: CGFloat = x == rect.minX ? 1 : -1
        let sy: CGFloat = y == rect.minY ? 1 : -1
        path.move(to: CGPoint(x: x, y: y + 24 * sy))
        path.addLine(to: CGPoint(x: x, y: y + 8 * sy))
        path.addQuadCurve(to: CGPoint(x: x + 8 * sx, y: y), control: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x + 24 * sx, y: y))
      }
    }
    return path
  }
}

private struct NativeCaptureSubjectFrame: View {
  @Environment(\.captureBranding) private var branding
  let subject: CaptureSubject
  var body: some View {
    GeometryReader { geometry in
      if subject.isFresh, let bounds = subject.bounds, subject.frameSize.width > 0, subject.frameSize.height > 0,
         subject.confidence >= 0.6, subject.state == "tracking" || subject.state == "stabilizing" {
        let scale = max(geometry.size.width / subject.frameSize.width, geometry.size.height / subject.frameSize.height)
        let width = subject.frameSize.width * scale
        let height = subject.frameSize.height * scale
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(NativeCaptureSubjectStatus(highlight: branding.highlight, subject: subject).color, lineWidth: 1.5)
          .frame(width: bounds.width * width, height: bounds.height * height)
          .position(x: bounds.midX * width - (width - geometry.size.width) / 2,
                    y: bounds.midY * height - (height - geometry.size.height) / 2)
          .opacity(0.9)
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}

private struct NativeCaptureSubjectStatus: View {
  let highlight: Color
  @Environment(\.captureLocalization) private var captureText
  let subject: CaptureSubject

  private var active: Bool { subject.isFresh && subject.hasBounds && subject.confidence >= 0.6 }
  private var focusing: Bool { active && subject.skipReason == "focus" }
  private var busy: Bool { focusing || (active && subject.state == "stabilizing") }
  var color: Color {
    if busy { return NativeCaptureStyle.warning }
    if active && subject.state == "tracking" { return highlight }
    return subject.unavailable ? NativeCaptureStyle.muted : .white
  }

  var body: some View {
    HStack(spacing: 6) {
      Group {
        if busy { ProgressView().tint(color).scaleEffect(0.65) }
        else { Circle().fill(color).frame(width: 6, height: 6).opacity(active ? 1 : 0.5) }
      }
      .frame(width: 14, height: 14)
      Text(captureText(title)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.8))
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(.black.opacity(0.2), in: Capsule())
    .allowsHitTesting(false)
  }

  private var title: String {
    if focusing { return "capture.subject.focus" }
    if busy { return "capture.subject.still" }
    if active && subject.state == "tracking" { return "capture.subject.ready" }
    return subject.unavailable ? "capture.subject.unavailable" : "capture.subject.find"
  }
}
