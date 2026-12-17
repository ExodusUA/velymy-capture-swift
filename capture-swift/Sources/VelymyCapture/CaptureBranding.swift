import SwiftUI

public struct CaptureBranding: Decodable, Sendable {
  public let logoUrl: String?
  public let accentColor: String?

  public init(logoUrl: String? = nil, accentColor: String? = nil) {
    self.logoUrl = logoUrl
    self.accentColor = accentColor
  }

  private var rgb: UInt32? {
    guard let hex = accentColor, hex.first == "#", hex.count == 7,
          hex.dropFirst().allSatisfy({ $0.isHexDigit }) else { return nil }
    return UInt32(hex.dropFirst(), radix: 16)
  }

  var primary: Color { rgb.map(NativeCaptureStyle.color) ?? NativeCaptureStyle.primary }
  var record: Color { rgb.map(NativeCaptureStyle.color) ?? NativeCaptureStyle.record }
  var highlight: Color { rgb.map(NativeCaptureStyle.color) ?? NativeCaptureStyle.mint }
  private var light: Bool {
    guard let rgb else { return false }
    let components = [16, 8, 0].map { shift -> Double in
      let x = Double((rgb >> shift) & 255) / 255
      return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }
    return components[0] * 0.2126 + components[1] * 0.7152 + components[2] * 0.0722 > 0.179
  }
  var onPrimary: Color { light ? .black : .white }
  var ink: Color { light ? NativeCaptureStyle.foreground : primary }
}

private enum BrandingKey: EnvironmentKey {
  static let defaultValue = CaptureBranding()
}

extension EnvironmentValues {
  var captureBranding: CaptureBranding {
    get { self[BrandingKey.self] }
    set { self[BrandingKey.self] = newValue }
  }
}

struct CaptureLogo: View {
  @Environment(\.captureBranding) private var branding

  private var defaultLogo: some View {
    HStack(spacing: 4) {
      Text("Velymy").font(.system(size: 22, weight: .bold)).tracking(-1).foregroundStyle(.white)
      NativeCaptureIcon(glyph: .leaf, size: 20, color: NativeCaptureStyle.accent)
    }
    .lineLimit(1)
    .minimumScaleFactor(0.75)
  }

  var body: some View {
    Group {
      if let raw = branding.logoUrl, let url = URL(string: raw), url.scheme?.lowercased() == "https" {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            image.resizable().scaledToFit().padding(.horizontal, 5).padding(.vertical, 3)
              .background(.white, in: RoundedRectangle(cornerRadius: 6))
          } else {
            defaultLogo
          }
        }
      } else {
        defaultLogo
      }
    }
    .frame(maxWidth: 104)
    .frame(height: 30)
  }
}
