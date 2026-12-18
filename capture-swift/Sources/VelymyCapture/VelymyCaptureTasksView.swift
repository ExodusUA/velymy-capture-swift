import SwiftUI

/// A task sheet can be shown from the partner app as well as from a capture presentation.
@MainActor
public struct VelymyCaptureTasksView: View {
  @ObservedObject private var queue: CaptureTaskQueue
  @State private var selected: UUID?
  @State private var discardFailed = false
  @State private var pendingDiscard: NativeCaptureTask?
  @State private var archiving = false
  private let onClose: () -> Void
  private let onOpenResult: (CaptureRecognition) -> Void
  private let captureText: CaptureLocalization
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(queue: CaptureTaskQueue, language: CaptureLanguage? = nil, onClose: @escaping () -> Void,
              onOpenResult: @escaping (CaptureRecognition) -> Void) {
    self.queue = queue
    self.onClose = onClose
    self.onOpenResult = onOpenResult
    captureText = CaptureLocalization(language: language)
  }

  public var body: some View {
    ZStack(alignment: .top) {
      NativeCaptureStyle.surface.ignoresSafeArea()
      if let task = queue.tasks.first(where: { $0.id == selected }) {
        detail(task)
      } else {
        list
      }
    }
    .accessibilityHidden(pendingDiscard != nil)
    .overlay {
      if let task = pendingDiscard {
        discardConfirmation(task)
          .transition(.opacity)
      }
    }
    .foregroundStyle(NativeCaptureStyle.foreground)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selected)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: pendingDiscard?.id)
    .onAppear { queue.start() }
    .environment(\.captureLocalization, captureText)
  }

  private var list: some View {
    VStack(spacing: 0) {
      Capsule().fill(NativeCaptureStyle.handle).frame(width: 36, height: 4)
        .padding(.vertical, 10).accessibilityHidden(true)
      HStack(spacing: 12) {
        Text(captureText("capture.tasks")).font(.system(size: 24, weight: .semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        NativeCaptureIconButton(.close, label: "capture.close", action: onClose)
      }
      .padding(.horizontal, 20)
      .padding(.bottom, 12)
      if queue.tasks.isEmpty {
        VStack(spacing: 24) {
          NativeCaptureIcon(glyph: .video, size: 32, color: NativeCaptureStyle.primary)
            .frame(width: 80, height: 80)
            .background(NativeCaptureStyle.success, in: RoundedRectangle(cornerRadius: 24))
          Text(captureText("capture.tasks.empty"))
            .font(.system(size: 14))
            .foregroundStyle(NativeCaptureStyle.muted)
            .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        List {
          if discardFailed {
            Text(captureText("capture.tasks.discardFailed"))
              .foregroundStyle(NativeCaptureStyle.muted)
              .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
          }
          ForEach(queue.tasks) { task in
            Button { selected = task.id } label: { NativeCaptureTaskRow(task: task, queue: queue) }
              .buttonStyle(NativeCapturePressStyle())
              .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
              .listRowBackground(Color.clear)
              .listRowSeparator(.hidden)
              .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !task.isActive {
                  Button {
                    if !archiving { pendingDiscard = task }
                  } label: {
                    Image(systemName: "trash")
                      .font(.system(size: 16, weight: .medium))
                  }
                  .accessibilityLabel(captureText("capture.tasks.discard"))
                  .tint(NativeCaptureStyle.danger)
                }
              }
          }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 20)
      }
    }
  }

  @ViewBuilder private func detail(_ task: NativeCaptureTask) -> some View {
    switch task.state {
    case .completed(let result):
      NativeCaptureTaskResult(result: result, loadMedia: { await queue.thumbnail(for: task, mediaId: $0) },
                              back: { selected = nil }, open: { onOpenResult(result) })
    case .recognizing(let result):
      NativeCaptureProgressScreen(title: "capture.recognize", progress: nil, recognition: result,
                                  backLabel: "capture.tasks.back", close: { selected = nil })
    case .uploading(let progress):
      NativeCaptureProgressScreen(title: "capture.upload", progress: progress, recognition: nil,
                                  backLabel: "capture.tasks.back", close: { selected = nil })
    case .failed(let retry):
      NativeCaptureMessageScreen(message: retry ? "capture.error.retry" : "capture.error.unavailable",
                               backLabel: "capture.tasks.back", close: { selected = nil }) {
        if retry {
          NativeCapturePrimaryButton(title: "capture.retry") { queue.retry(task.id) }
        }
      }
    default:
      NativeCaptureProgressScreen(title: "capture.tasks.waiting", progress: nil, recognition: nil,
                                  backLabel: "capture.tasks.back", close: { selected = nil })
    }
  }

  private func discardConfirmation(_ task: NativeCaptureTask) -> some View {
    ZStack {
      Color.black.opacity(0.4)
        .ignoresSafeArea()
        .onTapGesture { pendingDiscard = nil }
        .accessibilityHidden(true)
      VStack(spacing: 16) {
        NativeCaptureIcon(glyph: .trash, size: 24, color: NativeCaptureStyle.danger)
          .frame(width: 48, height: 48)
          .background(NativeCaptureStyle.danger.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        Text(captureText("capture.tasks.discardTitle"))
          .font(.system(size: 20, weight: .semibold))
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
        HStack(spacing: 8) {
          NativeCapturePrimaryButton(title: "capture.cancel", outline: true) { pendingDiscard = nil }
          Button(role: .destructive) {
            pendingDiscard = nil
            discard(task)
          } label: {
            Text(captureText("capture.tasks.discard"))
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity, minHeight: 48)
              .background(NativeCaptureStyle.danger, in: RoundedRectangle(cornerRadius: 16))
          }
          .buttonStyle(NativeCapturePressStyle())
        }
      }
      .padding(24)
      .frame(maxWidth: 400)
      .background(NativeCaptureStyle.surface, in: RoundedRectangle(cornerRadius: 24))
      .padding(20)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape) { pendingDiscard = nil }
    }
  }

  private func discard(_ task: NativeCaptureTask) {
    guard !archiving else { return }
    discardFailed = false
    archiving = true
    Task {
      defer { archiving = false }
      do { try await queue.discard(task) }
      catch { discardFailed = true }
    }
  }
}

struct NativeCaptureTasksButton: View {
  @Environment(\.captureLocalization) private var captureText
  @ObservedObject var queue: CaptureTaskQueue
  var dark = false
  let action: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      NativeCaptureIcon(glyph: .tasks, size: 24, color: dark ? NativeCaptureStyle.primary : .white)
        .overlay(alignment: .top) {
          if queue.tasks.contains(where: \.isActive), !reduceMotion {
            TimelineView(.periodic(from: .now, by: 1 / 30)) { context in
              let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
              Capsule()
                .fill(dark ? NativeCaptureStyle.accent : .white)
                .frame(width: 16, height: 2)
                .offset(y: 5 + 7 * (1 - cos(phase * 2 * .pi)))
            }
          }
        }
        .overlay(alignment: .bottomTrailing) {
          if let badge {
            ZStack {
              Circle().fill(dark ? (badge == .alert ? NativeCaptureStyle.danger : NativeCaptureStyle.primary) : .white)
                .frame(width: 8, height: 8)
              NativeCaptureIcon(glyph: badge, size: 7, color: dark ? .white : NativeCaptureStyle.primary)
            }
            .frame(width: 10, height: 10)
          }
        }
        .frame(width: 36, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(NativeCapturePressStyle())
    .accessibilityLabel(captureText("capture.tasks"))
  }

  private var badge: NativeCaptureGlyph? {
    if queue.tasks.contains(where: \.isActive) { return nil }
    if queue.tasks.contains(where: { task in
      switch task.state {
      case .failed: return true
      case .completed(let result): return result.status == .failed
      default: return false
      }
    }) { return .alert }
    return queue.tasks.isEmpty ? nil : .check
  }
}

private struct NativeCaptureTaskRow: View {
  @Environment(\.captureLocalization) private var captureText
  let task: NativeCaptureTask
  let queue: CaptureTaskQueue
  @State private var thumbnail: URL?

  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        RoundedRectangle(cornerRadius: 12).fill(NativeCaptureStyle.primaryTint)
        if let url = preview?.photos.first?.readUrl ?? thumbnail {
          AsyncImage(url: url) { image in image.resizable().scaledToFill() } placeholder: { ProgressView().controlSize(.small) }
        } else {
          NativeCaptureIcon(glyph: .video, size: 24, color: NativeCaptureStyle.primary)
        }
      }
      .frame(width: 56, height: 56)
      .clipShape(RoundedRectangle(cornerRadius: 12))
      VStack(alignment: .leading, spacing: 4) {
        Text(product?.title ?? preview?.title ?? captureText(status))
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(NativeCaptureStyle.foreground)
          .lineLimit(2)
        Text(task.date.formatted(date: .abbreviated, time: .shortened))
          .font(.system(size: 11))
          .foregroundStyle(NativeCaptureStyle.muted)
        if case .uploading(let progress?) = task.state {
          ProgressView(value: progress.fraction)
            .tint(NativeCaptureStyle.primary)
        }
      }
      Spacer(minLength: 0)
      NativeCaptureIcon(glyph: .chevron, size: 18, color: NativeCaptureStyle.muted)
    }
    .padding(10)
    .background(.white, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(NativeCaptureStyle.border))
    .task(id: product?.id) {
      if let product, let mediaId = product.coverMediaId ?? product.media.first?.id {
        thumbnail = await queue.thumbnail(for: task, mediaId: mediaId)
      }
    }
  }

  private var product: CaptureRecognizedProduct? {
    guard case .completed(let result) = task.state else { return nil }
    return result.completedProducts.first
  }

  private var preview: CaptureProductPreview? {
    guard case .recognizing(let result) = task.state else { return nil }
    return result?.preview?.first
  }

  private var status: String {
    switch task.state {
    case .pending, .waiting: return "capture.tasks.waiting"
    case .uploading: return "capture.upload"
    case .recognizing(let result): return result?.processing.map { "capture.stage.\($0.stage.rawValue)" } ?? "capture.recognize"
    case .completed(let result): return result.status.titleKey
    case .failed: return "capture.error.title"
    }
  }
}

@MainActor
struct NativeCaptureQueuedScreen: View {
  let task: NativeCaptureTask?
  let close: () -> Void
  let onNext: (() -> Void)?
  let retry: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      switch task?.state {
      case .recognizing(let result):
        NativeCaptureProgressScreen(title: "capture.recognize", progress: nil, recognition: result,
                                    hint: "capture.tasks.background", close: close)
      case .uploading(let progress):
        NativeCaptureProgressScreen(title: "capture.upload", progress: progress, recognition: nil,
                                    hint: "capture.tasks.background", close: close)
      case .failed(let retry):
        NativeCaptureMessageScreen(message: retry ? "capture.error.retry" : "capture.error.unavailable", close: close) {
          if retry {
            NativeCapturePrimaryButton(title: "capture.retry", action: self.retry)
          }
        }
      default:
        NativeCaptureProgressScreen(title: "capture.tasks.waiting", progress: nil, recognition: nil,
                                    hint: "capture.tasks.background", close: close)
      }
      if let onNext {
        NativeCapturePrimaryButton(title: "capture.recordNext", action: onNext)
          .padding(.horizontal, 20)
          .padding(.top, 4)
      }
    }
    .background(NativeCaptureStyle.canvas.ignoresSafeArea())
  }
}

extension CaptureRecognition {
  var completedProducts: [CaptureRecognizedProduct] {
    result?.products.compactMap {
      if case .completed(let product) = $0 { return product }
      return nil
    } ?? []
  }
}

extension CaptureRecognitionStatus {
  var titleKey: String {
    switch self {
    case .completed: return "capture.result.completed"
    case .partiallyCompleted: return "capture.result.partial"
    case .failed: return "capture.result.failed"
    default: return "capture.recognize"
    }
  }
}
