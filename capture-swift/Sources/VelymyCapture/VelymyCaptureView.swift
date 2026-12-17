import SwiftUI
import UIKit
import PhotosUI

/// Present as a full-screen cover. The host dismisses the cover when it receives an outcome.
@MainActor
public struct VelymyCaptureView: View {
  private let branding: CaptureBranding
  @StateObject private var flow: NativeCaptureFlow
  @State private var confirmExit = false
  @State private var showInstructions = false
  @State private var showTasks = false
  @State private var showPicker = false
  @State private var pickedVideo: PhotosPickerItem?
  @Environment(\.openURL) private var openURL
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(client: CaptureClient, mode: CaptureInputMode = .videoWithPhotos,
              returnWhen: CaptureReturnWhen = .completed, autoClose: Bool = true, draftStore: CaptureDraftStore? = nil,
              taskQueue: CaptureTaskQueue? = nil, newSession: (@Sendable (UUID) async throws -> CaptureClient)? = nil,
              language: CaptureLanguage? = nil, branding: CaptureBranding = .init(),
              onEvent: (@MainActor (CaptureViewEvent) -> Void)? = nil,
              onFinished: @escaping @MainActor (CaptureViewOutcome) -> Void) {
    self.branding = branding
    _flow = StateObject(wrappedValue: NativeCaptureFlow(client: client, mode: mode, returnWhen: returnWhen,
                                                        autoClose: autoClose, draftStore: draftStore, taskQueue: taskQueue,
                                                        newSession: newSession, language: language, onEvent: onEvent, onFinished: onFinished))
  }

  public var body: some View {
    let showsErrorDialog = cameraFailure != nil || flow.importErrorMessage != nil
    content
      .accessibilityHidden(showInstructions || showsErrorDialog)
      .allowsHitTesting(!showsErrorDialog)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .interactiveDismissDisabled()
      .onAppear { flow.taskQueue?.start(); flow.open() }
      .onDisappear { flow.close(notify: false) }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: screen)
      .alert(captureText("capture.leave.title"), isPresented: $confirmExit) {
        Button(captureText("capture.leave.confirm"), role: .destructive) { flow.close(notify: true) }
        Button(captureText("capture.leave.keep"), role: .cancel) {}
      } message: {
        Text(captureText(flow.exitMessage))
      }
      .overlay {
        if let failure = cameraFailure {
          NativeCaptureDialog(message: captureText(failure.message), actionTitle: "capture.retry",
                              action: flow.retry, dismiss: requestClose)
            .transition(.opacity)
        } else if let message = flow.importErrorMessage {
          NativeCaptureDialog(message: message, actionTitle: "capture.done",
                              action: { flow.importErrorMessage = nil })
            .transition(.opacity)
        } else if showInstructions {
          NativeCaptureDialog(title: "capture.help.instructions", message: captureText("capture.help.body"),
                              actionTitle: "capture.done", action: { showInstructions = false },
                              dismissOnBackdrop: true)
            .transition(.opacity)
        }
      }
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showInstructions || showsErrorDialog)
      .sheet(isPresented: $showTasks) {
        if let queue = flow.taskQueue {
          VelymyCaptureTasksView(queue: queue, language: captureText.language, onClose: { showTasks = false }) { result in
            showTasks = false
            flow.openTaskResult(result)
          }
          .presentationDetents([.large])
          .presentationDragIndicator(.hidden)
          .presentationCornerRadius(30)
          .preferredColorScheme(.light)
        }
      }
      .photosPicker(isPresented: $showPicker, selection: $pickedVideo, matching: .videos,
                    preferredItemEncoding: .current)
      .onChange(of: pickedVideo) { choice in
        guard let choice else { return }
        pickedVideo = nil
        flow.importVideo { try await choice.loadTransferable(type: CapturePickedVideo.self) }
      }
      .environment(\.captureLocalization, captureText)
      .environment(\.captureBranding, branding)
  }

  private var captureText: CaptureLocalization { flow.localization }

  private var cameraFailure: NativeCaptureFlow.Failure? {
    guard case .failure(let failure) = flow.phase, failure.overCamera else { return nil }
    return failure
  }

  @ViewBuilder private var content: some View {
    switch flow.phase {
    case .connecting, .loading, .camera, .recording, .saving:
      cameraScreen.transition(.opacity)
    case .review:
      reviewScreen.transition(.opacity)
    case .uploading(let progress):
      NativeCaptureProgressScreen(title: "capture.upload", progress: progress, recognition: nil, close: requestClose)
        .transition(.opacity)
    case .recognizing(let recognition):
      NativeCaptureProgressScreen(title: "capture.recognize", progress: nil, recognition: recognition, close: requestClose)
        .transition(.opacity)
    case .queued:
      queuedScreen.transition(.opacity)
    case .submitted:
      NativeCaptureMessageScreen(title: "capture.submitted", message: "capture.leave.submitted", close: requestClose) {
        NativeCapturePrimaryButton(title: "capture.done", action: requestClose)
      }
      .transition(.opacity)
    case .result(let result):
      resultScreen(result).transition(.opacity)
    case .failure(let failure) where failure.overCamera:
      cameraScreen.transition(.opacity)
    case .failure(let failure):
      NativeCaptureFailureScreen(failure: failure, close: requestClose, retry: flow.retry, settings: openSettings)
      .transition(.opacity)
    case .ending:
      Color(uiColor: .systemBackground).ignoresSafeArea()
        .accessibilityHidden(true)
    }
  }

  private var cameraScreen: some View {
    NativeCaptureCameraScreen(flow: flow, close: requestClose, help: { showInstructions = true },
                              tasks: openTasks, chooseVideo: chooseVideo)
  }

  private var queuedScreen: some View {
    let next: (() -> Void)? = flow.canRecordNext ? { flow.recordNext() } : nil
    return NativeCaptureQueuedScreen(task: flow.queuedTask, close: requestClose, onNext: next, retry: flow.retry)
  }

  @ViewBuilder private var reviewScreen: some View {
    if let media = flow.media {
      let next: (() -> Void)? = flow.canRecordNext ? { flow.recordNext() } : nil
      NativeCaptureReviewScreen(videoURL: media.video.url, close: requestClose, retake: flow.retake, confirm: flow.confirm,
                                recordNext: next, queue: flow.taskQueue, tasks: openTasks)
    }
  }

  private func resultScreen(_ result: CaptureRecognition) -> some View {
    NativeCaptureTaskResult(result: result, loadMedia: { await flow.resultMedia($0) }, actionTitle: "capture.done",
                            back: { flow.completeResult(result) }, open: { flow.completeResult(result) })
      .foregroundStyle(NativeCaptureStyle.foreground)
      .background(NativeCaptureStyle.canvas.ignoresSafeArea())
      .preferredColorScheme(.light)
  }

  private var screen: Int {
    switch flow.phase {
    case .connecting, .loading, .camera, .recording, .saving: return 0
    case .review: return 1
    case .uploading, .recognizing, .queued: return 2
    case .result, .submitted: return 5
    case .failure(let failure): return failure.overCamera ? 0 : 3
    case .ending: return 4
    }
  }

  private func requestClose() {
    if flow.shouldConfirmExit { confirmExit = true }
    else { flow.close(notify: true) }
  }

  private func chooseVideo() {
    if flow.isCameraReady, flow.canChooseVideo { showPicker = true }
  }

  private func openTasks() {
    if case .ending = flow.phase { return }
    if flow.taskQueue != nil { showTasks = true }
  }

  private func openSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
  }
}

private struct NativeCaptureDialog: View {
  @Environment(\.captureLocalization) private var captureText
  var title = "capture.error.title"
  let message: String
  let actionTitle: String
  let action: () -> Void
  var dismiss: (() -> Void)? = nil
  var dismissOnBackdrop = false
  @AccessibilityFocusState private var headingFocused: Bool

  var body: some View {
    ZStack {
      Color.black.opacity(0.4)
        .ignoresSafeArea()
        .onTapGesture { if dismissOnBackdrop { action() } }
        .accessibilityHidden(true)

      ViewThatFits(in: .vertical) {
        card
        ScrollView { card }
      }
      .frame(maxWidth: 340)
      .padding(20)
      .accessibilityAddTraits(.isModal)
      .accessibilityAction(.escape, dismiss ?? action)
      .onAppear { headingFocused = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(captureText(title))
        .font(.headline)
        .foregroundStyle(NativeCaptureStyle.foreground)
        .accessibilityAddTraits(.isHeader)
        .accessibilityFocused($headingFocused)
      Text(message)
        .font(.subheadline)
        .foregroundStyle(NativeCaptureStyle.muted)
      VStack(spacing: 8) {
        NativeCapturePrimaryButton(title: actionTitle, action: action)
        if let dismiss {
          NativeCapturePrimaryButton(title: "capture.close", outline: true, action: dismiss)
        }
      }
      .padding(.top, 4)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(20)
    .background(NativeCaptureStyle.surface, in: RoundedRectangle(cornerRadius: 24))
    .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(NativeCaptureStyle.border))
  }
}
