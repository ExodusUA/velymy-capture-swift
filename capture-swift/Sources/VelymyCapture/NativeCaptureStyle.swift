import SwiftUI

enum NativeCaptureStyle {
  static let primary = color(0x123e2e)
  static let primaryTint = color(0xe6eee6)
  static let soft = color(0x3d6857)
  static let mint = color(0xa9eed0)
  static let panel = color(0x181c1b)
  static let control = color(0x272e2b)
  static let edge = color(0x38403d)
  static let record = color(0xc2ded1)
  static let canvas = color(0xf8f7f5)
  static let surface = Color.white
  static let foreground = color(0x0b1212)
  static let muted = color(0x777d86)
  static let border = color(0xe7e5e4)
  static let handle = color(0xd6d3d1)
  static let success = color(0xd1fae5)
  static let accent = color(0x91b49b)
  static let danger = color(0xdc2626)
  static let warning = color(0xfb923c)

  static func color(_ rgb: UInt32) -> Color {
    Color(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
  }
}

struct NativeCaptureHeader<Leading: View, Trailing: View>: View {
  @Environment(\.captureLocalization) private var captureText
  let title: String
  var camera = false
  var backLabel = "capture.close"
  var actionWidth: CGFloat = 44
  let close: () -> Void
  @ViewBuilder let leading: () -> Leading
  @ViewBuilder let trailing: () -> Trailing

  var body: some View {
    HStack(spacing: camera ? 8 : 12) {
      HStack(spacing: 0) {
        NativeCaptureIconButton(camera ? .cameraClose : .back, label: backLabel,
                                style: camera ? .light : .framed, action: close)
        leading()
      }
      .frame(width: actionWidth, alignment: .leading)
      if camera && title == "capture.record" {
        CaptureLogo()
          .frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(captureText(title))
          .accessibilityAddTraits(.isHeader)
      } else {
        Text(captureText(title))
          .font(.system(size: camera ? 16 : 18, weight: .semibold))
          .tracking(camera ? 0 : -0.3)
          .foregroundStyle(camera ? .white : NativeCaptureStyle.foreground)
          .lineLimit(camera ? 1 : 2)
          .minimumScaleFactor(0.82)
          .multilineTextAlignment(.center)
          .accessibilityAddTraits(.isHeader)
          .frame(maxWidth: .infinity)
      }
      Color.clear
        .frame(width: actionWidth, height: 44)
        .overlay(alignment: .trailing) { trailing() }
    }
    .padding(.horizontal, camera ? 16 : 20)
    .padding(.top, camera ? 12 : 4)
    .padding(.bottom, camera ? 12 : 8)
  }
}

extension NativeCaptureHeader where Leading == EmptyView, Trailing == EmptyView {
  init(title: String, backLabel: String = "capture.close", close: @escaping () -> Void) {
    self.init(title: title, backLabel: backLabel, close: close, leading: { EmptyView() }, trailing: { EmptyView() })
  }
}

struct NativeCaptureIconButton: View {
  @Environment(\.captureBranding) private var branding
  @Environment(\.captureLocalization) private var captureText
  enum Style { case light, dark, filled, framed, selected }
  let icon: NativeCaptureGlyph
  let label: String
  var style: Style
  let action: () -> Void

  init(_ icon: NativeCaptureGlyph, label: String, style: Style = .dark, action: @escaping () -> Void) {
    self.icon = icon
    self.label = label
    self.style = style
    self.action = action
  }

  var body: some View {
    Button(action: action) {
      NativeCaptureIcon(glyph: icon, size: style == .framed ? 22 : 24, color: foreground)
        .frame(width: style == .filled ? 48 : 44, height: style == .filled ? 48 : 44)
        .background(background, in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: style == .framed ? 0.5 : 1))
        .contentShape(Rectangle())
    }
    .buttonStyle(NativeCapturePressStyle())
    .accessibilityLabel(captureText(label))
  }

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: style == .framed ? 16 : 24) }
  private var foreground: Color {
    switch style {
    case .dark, .framed: return NativeCaptureStyle.foreground
    case .selected: return branding.highlight
    default: return .white
    }
  }
  private var background: Color {
    switch style {
    case .filled, .selected: return NativeCaptureStyle.control
    case .framed: return .white
    default: return .clear
    }
  }
  private var border: Color {
    switch style {
    case .filled: return NativeCaptureStyle.edge
    case .framed: return NativeCaptureStyle.border
    default: return .clear
    }
  }
}

struct NativeCapturePrimaryButton: View {
  @Environment(\.captureBranding) private var branding
  @Environment(\.captureLocalization) private var captureText
  let title: String
  var outline = false
  var leading: NativeCaptureGlyph?
  var trailing: NativeCaptureGlyph?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        if let leading { NativeCaptureIcon(glyph: leading, size: 18, color: color) }
        Text(captureText(title))
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(color)
          .multilineTextAlignment(.center)
        if let trailing { NativeCaptureIcon(glyph: trailing, size: 18, color: color) }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: 48)
      .background(outline ? .white : branding.primary, in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(outline ? NativeCaptureStyle.border : .clear))
    }
    .buttonStyle(NativeCapturePressStyle())
  }

  private var color: Color { outline ? branding.ink : branding.onPrimary }
}

struct NativeCapturePressStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(isEnabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
  }
}

struct NativeCaptureCard<Content: View>: View {
  var padding: CGFloat = 12
  @ViewBuilder let content: () -> Content

  var body: some View {
    content()
      .padding(padding)
      .frame(maxWidth: 560)
      .background(.white, in: RoundedRectangle(cornerRadius: 24))
      .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(NativeCaptureStyle.border))
      .frame(maxWidth: .infinity)
  }
}
