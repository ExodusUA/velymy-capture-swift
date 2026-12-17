import SwiftUI
import UIKit

struct NativeCaptureProgressScreen: View {
  @Environment(\.captureBranding) private var branding
  @Environment(\.captureLocalization) private var captureText
  let title: String
  let progress: CaptureUploadProgress?
  let recognition: CaptureRecognition?
  var backLabel = "capture.close"
  var hint: String?
  let close: () -> Void
  @State private var selected: Int?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var recognizing: Bool {
    recognition != nil || title == "capture.recognize"
  }

  var body: some View {
    VStack(spacing: 0) {
      NativeCaptureHeader(title: title, backLabel: backLabel, close: close) {
        EmptyView()
      } trailing: {
        Color.clear.frame(height: 44).accessibilityHidden(true)
      }
      NativeCaptureCard {
        VStack(alignment: .leading, spacing: 12) {
          NativeCaptureRecognitionPreview(photos: photoEntries.map { ($0.photo, $0.product.photoState == .ready) }, selected: $selected,
                                          scanning: recognizing)
          if recognizing {
            caption(previewProduct)
              .layoutPriority(1)
          }
          stage
        }
      }
      .padding(.horizontal, 20)
      .padding(.top, 12)
      .padding(.bottom, 8)
    }
    .background(NativeCaptureStyle.canvas.ignoresSafeArea())
    .tint(branding.primary)
    .preferredColorScheme(.light)
  }

  private var photoEntries: [(product: CaptureProductPreview, photo: CaptureProductPreview.Photo)] {
    (recognition?.preview ?? []).flatMap { product in product.photos.map { (product, $0) } }
  }

  private var previewProduct: CaptureProductPreview? {
    if let selected, photoEntries.indices.contains(selected) { return photoEntries[selected].product }
    return photoEntries.first?.product ?? recognition?.preview?.first(where: { previewTitle(for: $0) != nil })
  }

  private var stage: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        NativeCaptureRecognitionSpinner()
        Text(captureText(title)).font(.system(size: 10)).foregroundStyle(NativeCaptureStyle.muted)
      }
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 12) {
          stageHeading
            .id(stageTitle)
            .transition(.opacity.combined(with: .offset(y: 6)))
          if let fraction {
            Text(fraction.formatted(.percent.precision(.fractionLength(0))))
              .font(.system(size: 24))
              .monospacedDigit()
              .foregroundStyle(NativeCaptureStyle.foreground)
              .fixedSize()
          }
        }
        if let fraction {
          Capsule().fill(branding.primary.opacity(0.12))
            .overlay(alignment: .leading) {
              Rectangle().fill(branding.primary)
                .scaleEffect(x: fraction, y: 1, anchor: .leading)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: fraction)
            }
            .frame(height: 3)
            .clipShape(Capsule())
            .accessibilityHidden(true)
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: stageTitle)
    }
    .padding(12)
    .fixedSize(horizontal: false, vertical: true)
    .background(NativeCaptureStyle.canvas, in: RoundedRectangle(cornerRadius: 16))
  }

  private var stageHeading: some View {
    HStack(spacing: 10) {
      NativeCaptureIcon(glyph: icon, size: 16, color: NativeCaptureStyle.soft)
        .frame(width: 32, height: 32)
        .background(.white, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(NativeCaptureStyle.border))
      VStack(alignment: .leading, spacing: 2) {
        Text(captureText(stageTitle))
          .font(.system(size: 17, weight: .medium)).foregroundStyle(NativeCaptureStyle.foreground)
        Text(captureText(blurb)).font(.system(size: 11)).foregroundStyle(NativeCaptureStyle.muted)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func previewTitle(for product: CaptureProductPreview?) -> String? {
    guard let title = product?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
    return title
  }

  private func caption(_ product: CaptureProductPreview?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        NativeCaptureIcon(glyph: .price, size: 12, color: NativeCaptureStyle.muted)
        Text(captureText("capture.preview")).font(.system(size: 11)).foregroundStyle(NativeCaptureStyle.muted)
      }
      if let title = previewTitle(for: product) {
        Text(title).font(.system(size: 18, weight: .medium)).tracking(-0.3).lineLimit(2)
          .foregroundStyle(NativeCaptureStyle.foreground)
        if product?.titleStatus == .provisional {
          Text(captureText("capture.preview.provisional")).font(.system(size: 11)).foregroundStyle(NativeCaptureStyle.muted)
        }
      } else {
        GeometryReader { proxy in
          VStack(alignment: .leading, spacing: 8) {
            ForEach([0.62, 0.76, 0.24], id: \.self) { fraction in
              RoundedRectangle(cornerRadius: 4).fill(NativeCaptureStyle.handle)
                .frame(width: proxy.size.width * fraction, height: fraction == 0.76 ? 8 : 12)
            }
          }
          .padding(.vertical, 4)
        }
        .frame(height: 56)
        .accessibilityHidden(true)
      }
    }
    .padding(.horizontal, 4)
    .padding(.vertical, 2)
    .fixedSize(horizontal: false, vertical: true)
  }

  private var fraction: Double? {
    if let progress, progress.totalBytes > 0 {
      return progress.fraction
    }
    let steps = recognition?.processing?.steps.filter { $0.status != .skipped } ?? []
    return steps.isEmpty ? nil : Double(steps.filter { $0.status == .completed }.count) / Double(steps.count)
  }

  private var stageTitle: String {
    if let stage = recognition?.processing?.stage { return "capture.stage.\(stage.rawValue)" }
    if recognition?.status == .queued { return "capture.stage.queued" }
    if fraction == 1, title == "capture.upload" { return "capture.upload.verifying" }
    return title
  }

  private var blurb: String {
    if let hint { return hint }
    if backLabel == "capture.tasks.back" { return "capture.tasks.background" }
    return title == "capture.upload" ? "capture.upload.hint" : "capture.recognize.hint"
  }

  private var icon: NativeCaptureGlyph {
    switch recognition?.processing?.stage {
    case .selectingImages, .generatingImages, .scoringImages: return .image
    case .recognizingProducts: return .edit
    case .preparingResults: return .eye
    default: return .video
    }
  }
}

private struct NativeCaptureRecognitionPreview: View {
  @Environment(\.captureBranding) private var branding
  let photos: [(photo: CaptureProductPreview.Photo, ready: Bool)]
  @Binding var selected: Int?
  let scanning: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var images: [URL: UIImage] = [:]
  @State private var failedURLs: Set<URL> = []
  @State private var displayedURL: URL?
  private let thumbnailSize: CGFloat = 36
  private let thumbnailSpacing: CGFloat = 6
  private let thumbnailPadding: CGFloat = 6

  var body: some View {
    let position = (selected.flatMap { photos.indices.contains($0) ? $0 : nil }) ?? 0
    let requested = photos.indices.contains(position) ? photos[position] : nil
    let requestedURL = requested?.photo.readUrl
    let loadedURL = requestedURL.flatMap { images[$0] == nil ? nil : $0 }
    let visible = loadedURL != nil ? requested : photos.first { $0.photo.readUrl == displayedURL }
    let urls = Set(photos.map(\.photo.readUrl))

    return NativeCaptureStyle.canvas
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        if let requestedURL, failedURLs.contains(requestedURL) {
          NativeCaptureIcon(glyph: .alert, size: 24, color: NativeCaptureStyle.muted)
        } else if let visible, let image = images[visible.photo.readUrl] {
          NativeCaptureScanningPhoto(image: Image(uiImage: image), ready: visible.ready)
            .id(visible.photo.readUrl)
        } else {
          placeholder
        }
      }
      .overlay {
        if scanning && !reduceMotion { NativeCaptureScanLine() }
      }
      .overlay(alignment: .topLeading) {
        if photos.count > 1 {
          Text("\(position + 1) / \(photos.count)")
            .font(.system(size: 11)).foregroundStyle(branding.ink)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.white, in: RoundedRectangle(cornerRadius: 8)).padding(8)
        }
      }
      .overlay(alignment: .bottom) {
        if photos.count > 1 {
          thumbnails(position: position)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 16))
      .onChange(of: loadedURL) { url in
        if let url { displayedURL = url }
      }
      .task(id: urls) { await loadPhotos(urls) }
  }

  @MainActor private func loadPhotos(_ urls: Set<URL>) async {
    guard !Task.isCancelled else { return }
    images = images.filter { urls.contains($0.key) }
    failedURLs = []

    await withTaskGroup(of: (URL, Data?).self) { group in
      for url in urls where images[url] == nil {
        group.addTask {
          do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let response = response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else { return (url, nil) }
            return (url, data)
          } catch {
            return (url, nil)
          }
        }
      }
      for await (url, data) in group {
        guard !Task.isCancelled else { return }
        if let data, let image = UIImage(data: data) {
          images[url] = image
        } else {
          failedURLs.insert(url)
        }
      }
    }
  }

  private func thumbnails(position: Int) -> some View {
    let contentWidth = CGFloat(photos.count) * thumbnailSize
      + CGFloat(photos.count - 1) * thumbnailSpacing + 2 * thumbnailPadding

    return GeometryReader { geometry in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: thumbnailSpacing) {
          ForEach(photos.indices, id: \.self) { index in
            Button { selected = index } label: {
              Group {
                if let image = images[photos[index].photo.readUrl] {
                  Image(uiImage: image).resizable().scaledToFill()
                } else {
                  NativeCaptureStyle.canvas
                }
              }
                .frame(width: thumbnailSize, height: thumbnailSize)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(index == position ? branding.primary : NativeCaptureStyle.border))
            }
            .buttonStyle(NativeCapturePressStyle())
            .accessibilityLabel(Text("\(index + 1) / \(photos.count)"))
          }
        }
        .padding(thumbnailPadding)
      }
      .frame(width: min(contentWidth, geometry.size.width))
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .background(.white, in: RoundedRectangle(cornerRadius: 12))
      .frame(maxWidth: .infinity)
    }
    .frame(height: thumbnailSize + 2 * thumbnailPadding)
    .padding(8)
  }

  private var placeholder: some View {
    NativeCaptureIcon(glyph: .image, size: 30, color: NativeCaptureStyle.soft)
      .frame(width: 60, height: 60)
      .background(NativeCaptureStyle.primaryTint, in: RoundedRectangle(cornerRadius: 16))
  }
}

private struct NativeCaptureRecognitionSpinner: View {
  @Environment(\.captureBranding) private var branding
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if reduceMotion {
      ring
    } else {
      TimelineView(.periodic(from: .now, by: 1 / 30)) { context in
        let turns = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1)
        ring.rotationEffect(.degrees(turns * 360))
      }
    }
  }

  private var ring: some View {
    ZStack {
      Circle().strokeBorder(NativeCaptureStyle.border, lineWidth: 4 / 3)
      Circle().trim(from: 0, to: 1 / .pi)
        .stroke(branding.primary, style: StrokeStyle(lineWidth: 4 / 3, lineCap: .round))
        .padding(2 / 3)
    }
    .frame(width: 40 / 3, height: 40 / 3)
    .frame(width: 16, height: 16)
    .accessibilityHidden(true)
  }
}

private struct NativeCaptureScanningPhoto: View {
  @Environment(\.captureBranding) private var branding
  let image: Image
  let ready: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geometry in
      ZStack {
        image.resizable().scaledToFill()
          .frame(width: geometry.size.width, height: geometry.size.height)
          .scaleEffect(1.08)
          .blur(radius: 28)
          .overlay(branding.primary.opacity(0.12))
          .accessibilityHidden(true)
        image.resizable().scaledToFit()
          .blur(radius: 3)
          .accessibilityHidden(ready)
        image.resizable().scaledToFit()
          .opacity(ready ? 1 : 0)
          .accessibilityHidden(!ready)
      }
      .frame(width: geometry.size.width, height: geometry.size.height)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.64), value: ready)
    }
  }
}

private struct NativeCaptureScanLine: View {
  @Environment(\.scenePhase) private var scenePhase
  @State private var started = Date()

  var body: some View {
    if scenePhase == .active {
      TimelineView(.animation(minimumInterval: 1 / 30)) { context in
        Canvas { layer, size in
          let time = max(0, context.date.timeIntervalSince(started)).truncatingRemainder(dividingBy: 4.2) / 4.2
          let movement = time < 0.5 ? 4 * pow(time, 3) : 1 - pow(-2 * time + 2, 3) / 2
          let opacity = min(movement * 10, (1 - movement) / 0.15, 1) * 0.81
          let line = CGRect(x: 0, y: movement * max(0, size.height - 1), width: size.width, height: 1)
          layer.fill(Path(line), with: .linearGradient(Gradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white.opacity(opacity), location: 0.2),
            .init(color: .white.opacity(opacity), location: 0.8), .init(color: .clear, location: 1),
          ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
        }
      }
      .onAppear { started = Date() }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }
}

struct NativeCaptureFailureScreen: View {
  let failure: NativeCaptureFlow.Failure
  let close: () -> Void
  let retry: () -> Void
  let settings: () -> Void

  var body: some View {
    NativeCaptureMessageScreen(title: failure.message == "capture.error.noPhotos" ? "capture.error.noPhotosTitle" : "capture.error.title",
                             message: failure.message, close: close) {
      if failure.settings {
        NativeCapturePrimaryButton(title: "capture.settings", action: settings)
      }
      if failure.retry != nil {
        NativeCapturePrimaryButton(title: failure.retry == .retake ? "capture.retake" : "capture.retry", action: retry)
      }
    }
  }
}

struct NativeCaptureMessageScreen<Actions: View>: View {
  @Environment(\.captureLocalization) private var captureText
  var title = "capture.error.title"
  let message: String
  var backLabel = "capture.close"
  let close: () -> Void
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    VStack(spacing: 0) {
      NativeCaptureHeader(title: title, backLabel: backLabel, close: close) {
        EmptyView()
      } trailing: {
        Color.clear.frame(height: 44).accessibilityHidden(true)
      }
      .padding(.top, 12)

      GeometryReader { viewport in
        ScrollView {
          VStack(spacing: 20) {
            Text(captureText(message))
              .font(.system(size: 16))
              .lineSpacing(5)
              .multilineTextAlignment(.center)
              .foregroundStyle(NativeCaptureStyle.foreground)
              .frame(maxWidth: .infinity)
            actions()
          }
          .padding(24)
          .frame(maxWidth: 480)
          .background(NativeCaptureStyle.surface, in: RoundedRectangle(cornerRadius: 24))
          .frame(maxWidth: .infinity, minHeight: max(0, viewport.size.height - 40))
          .padding(20)
        }
      }
    }
    .background(NativeCaptureStyle.canvas.ignoresSafeArea())
    .preferredColorScheme(.light)
  }
}
