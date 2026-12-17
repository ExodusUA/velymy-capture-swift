# Velymy Capture SDK for Swift

Velymy Capture adds a native SwiftUI camera and recognition flow to iOS apps. It records video, uploads capture media, and returns a submission ID or recognition result. The package includes the Camera Core XCFramework for iPhone and the iOS Simulator.

## Installation

The SDK requires iOS 16.4 or later.

1. In Xcode, choose **File → Add Package Dependencies**.
2. Enter `https://github.com/ExodusUA/velymy-capture-swift.git` and select version `0.1.0`.
3. Add the `VelymyCapture` product to your app target.

## Open the capture screen

Add `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` to your app's `Info.plist` with user-facing explanations. Create a capture session on your backend and pass the session response to the SDK. Keep your Velymy integration API key on the backend.

```swift
import Foundation
import SwiftUI
import VelymyCapture

func makeCaptureClient(
    sessionJSON: Data,
    refreshCredentials: @escaping @Sendable (UUID) async throws -> Data
) throws -> CaptureClient {
    let bundle = try CaptureSessionBundle.decode(sessionJSON)
    return try CaptureClient(bundle: bundle) { sessionID in
        let json = try await refreshCredentials(sessionID)
        return try CaptureCredentials.decode(json)
    }
}

struct CaptureScreen: View {
    let client: CaptureClient
    let onFinished: @MainActor (CaptureViewOutcome) -> Void

    var body: some View {
        VelymyCaptureView(client: client, onFinished: onFinished)
    }
}
```

Present `CaptureScreen` in a full-screen cover and use `onFinished` to dismiss it and handle the outcome in your app. See the partner guide for session creation and token refresh. [Velymy integration guide](https://partners.velymy.lt/docs#sdk)

## License

Use and distribution are governed by the Velymy SDK license and your applicable partner agreement. [License](LICENSE) · [Third-party notices](THIRD_PARTY_NOTICES.md)
