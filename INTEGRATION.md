# Velymy Capture SDK for Swift

Use iOS 16.4 or later. Add this Git repository in Xcode through **File → Add Package Dependencies**, select version `0.1.1`, and link the `VelymyCapture` product to your app target.

Add `NSCameraUsageDescription` and `NSMicrophoneUsageDescription` to your app's `Info.plist`. For each capture, request a session from your backend, create a `CaptureClient`, and present `VelymyCaptureView`. Keep the Velymy API key on your backend. [Velymy integration guide](https://partners.velymy.lt/docs#sdk)
