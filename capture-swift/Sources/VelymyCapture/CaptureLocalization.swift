import SwiftUI

public enum CaptureLanguage: String, Sendable {
  case en, uk, pl, lt
}

struct CaptureLocalization {
  let language: CaptureLanguage?

  private static let resources: Bundle = {
    #if SWIFT_PACKAGE
    return .module
    #else
    for base in [Bundle(for: CaptureResourceMarker.self), .main] {
      if let url = base.url(forResource: "VelymyCaptureResources", withExtension: "bundle"), let bundle = Bundle(url: url) {
        return bundle
      }
    }
    return .main
    #endif
  }()

  private var bundle: Bundle {
    guard let language, let path = Self.resources.path(forResource: language.rawValue, ofType: "lproj"),
          let localized = Bundle(path: path) else { return Self.resources }
    return localized
  }

  func callAsFunction(_ key: String) -> String {
    bundle.localizedString(forKey: key, value: Self.resources.localizedString(forKey: key, value: key, table: nil), table: nil)
  }

  func format(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: self(key), locale: language.map { Locale(identifier: $0.rawValue) } ?? .current, arguments: arguments)
  }
}

#if !SWIFT_PACKAGE
private final class CaptureResourceMarker: NSObject {}
#endif

private enum CaptureLocalizationKey: EnvironmentKey {
  static let defaultValue = CaptureLocalization(language: nil)
}

extension EnvironmentValues {
  var captureLocalization: CaptureLocalization {
    get { self[CaptureLocalizationKey.self] }
    set { self[CaptureLocalizationKey.self] = newValue }
  }
}
