import SwiftUI
import PhotosUI
import UIKit

struct NativeCaptureTaskResult: View {
  @Environment(\.captureLocalization) private var captureText
  let result: CaptureRecognition
  var loadMedia: ((UUID) async -> URL?)?
  var actionTitle = "capture.tasks.open"
  let back: () -> Void
  let open: () -> Void
  @State private var selected: UUID?
  @State private var showProducts = false
  @State private var photosByItem: [UUID: [NativeReviewPhoto]] = [:]

  var body: some View {
    VStack(spacing: 0) {
      resultHeader(title, back: back)
      if items.count > 1 { productStrip }
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if items.count <= 1 && result.completedProducts.isEmpty { Text(hint).font(.system(size: 15)).foregroundStyle(NativeCaptureStyle.muted) }
          if let index = current {
            NativeCaptureProduct(item: items[index], number: index + 1, loadMedia: loadMedia, photos: photos(for: items[index]))
              .id(items[index].itemId)
          }
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
      }
      NativeCapturePrimaryButton(title: actionTitle, action: open)
        .padding(.horizontal, 20)
        .padding(.top, 4)
    }
    .sheet(isPresented: $showProducts) {
      VStack(alignment: .leading, spacing: 8) {
        resultHeader("capture.result.items") { showProducts = false }
        ScrollView {
          VStack(spacing: 8) {
            ForEach(items.indices, id: \.self) { index in
              productChoice(index, expanded: true)
            }
          }
          .padding(.horizontal, 20)
        }
      }
      .background(NativeCaptureStyle.canvas.ignoresSafeArea())
    }
  }

  private func resultHeader(_ title: String, back: @escaping () -> Void) -> some View {
    NativeCaptureHeader(title: title, backLabel: "capture.tasks.back", close: back) {
      EmptyView()
    } trailing: {
      Color.clear.frame(height: 44).accessibilityHidden(true)
    }
    .frame(maxWidth: .infinity)
    .padding(.top, 12)
  }

  private var productStrip: some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { showProducts = true } label: {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 4) {
            Text(captureText("capture.result.items")).font(.system(size: 16, weight: .semibold))
            Text(hint).font(.system(size: 12)).foregroundStyle(NativeCaptureStyle.muted)
          }
          Spacer()
          NativeCaptureIcon(glyph: .chevron, size: 18, color: NativeCaptureStyle.primary)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(minHeight: 44)
      }
      .buttonStyle(NativeCapturePressStyle())
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 10) {
          ForEach(items.indices, id: \.self) { productChoice($0, expanded: false) }
        }
        .padding(.horizontal, 20)
      }
      .padding(.bottom, 12)
    }
    .background(alignment: .bottom) { Rectangle().fill(NativeCaptureStyle.border).frame(height: 0.5) }
  }

  private func productChoice(_ index: Int, expanded: Bool) -> some View {
    let item = items[index]
    let active = current == index
    return Button {
      selected = item.itemId
      if expanded { showProducts = false }
    } label: {
      HStack(spacing: 8) {
        if let local = photosByItem[item.itemId]?.first?.image {
          Color.clear.overlay { Image(uiImage: local).resizable().scaledToFill() }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        } else if case .completed(let product) = item,
                  let image = photosByItem[item.itemId]?.first?.id ?? product.approvedImage, let loadMedia {
          NativeCaptureResultImage(media: image, size: 48, load: loadMedia)
        } else {
          NativeCaptureIcon(glyph: .image, size: 22, color: NativeCaptureStyle.soft)
            .frame(width: 48, height: 48)
            .background(NativeCaptureStyle.primaryTint, in: RoundedRectangle(cornerRadius: 10))
        }
        VStack(alignment: .leading, spacing: 4) {
          Text(item.title(number: index + 1, localization: captureText)).font(.system(size: 12, weight: .semibold)).lineLimit(2)
          Text(captureText(item.isFailed ? "capture.result.failed" : "capture.done"))
            .font(.system(size: 12)).foregroundStyle(NativeCaptureStyle.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if expanded && active { NativeCaptureIcon(glyph: .check, size: 18, color: NativeCaptureStyle.primary) }
      }
      .padding(12)
      .frame(width: expanded ? nil : 192)
      .background(active ? NativeCaptureStyle.primaryTint : .white, in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(active ? NativeCaptureStyle.primary : NativeCaptureStyle.border))
    }
    .buttonStyle(NativeCapturePressStyle())
  }

  private func photos(for item: CaptureProductResult) -> Binding<[NativeReviewPhoto]> {
    guard case .completed(let product) = item else { return .constant([]) }
    let ids = product.media.map(\.id)
    let ordered = product.approvedImage.flatMap { ids.contains($0) ? $0 : nil }
      .map { cover in [cover] + ids.filter { $0 != cover } } ?? ids
    return Binding(
      get: { photosByItem[product.id] ?? ordered.map { NativeReviewPhoto(id: $0) } },
      set: { photosByItem[product.id] = $0 }
    )
  }

  private var items: [CaptureProductResult] { result.result?.products ?? [] }
  private var current: Int? {
    guard !items.isEmpty else { return nil }
    return items.firstIndex(where: { $0.itemId == selected }) ?? 0
  }
  private var title: String {
    if result.completedProducts.isEmpty { return "capture.result.failed" }
    return result.status == .partiallyCompleted ? result.status.titleKey : "capture.result.review"
  }
  private var hint: String {
    if title == "capture.result.failed" { return captureText("capture.result.failedHint") }
    let key = result.status == .partiallyCompleted ? "capture.result.partialHint" : "capture.result.completedHint"
    return captureText.format(key, result.completedProducts.count)
  }
}

private struct NativeCaptureProduct: View {
  @Environment(\.captureLocalization) private var captureText
  let item: CaptureProductResult
  let number: Int
  let loadMedia: ((UUID) async -> URL?)?

  @Binding var photos: [NativeReviewPhoto]

  var body: some View {
    if case .completed(let product) = item {
      VStack(alignment: .leading, spacing: 12) {
        overview(product)
        NativeCaptureResultGallery(photos: $photos, loadMedia: loadMedia)
        if let description = product.description, !description.isEmpty {
          Text(description).font(.system(size: 16)).lineSpacing(4).textSelection(.enabled)
            .padding(.top, 4)
        }
        details(product)
      }
    } else {
      resultCard {
        Text(captureText.format("capture.result.itemFailed", number))
          .font(.system(size: 15)).foregroundStyle(NativeCaptureStyle.muted)
      }
    }
  }

  private func overview(_ product: CaptureRecognizedProduct) -> some View {
    let condition = product.product.condition.map { captureText("capture.condition.\($0.rawValue)") }
    let summary = [product.product.category, condition].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    return VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 12) {
        Text(item.title(number: number, localization: captureText)).font(.system(size: 22, weight: .semibold)).tracking(-0.5)
          .lineLimit(2).accessibilityAddTraits(.isHeader).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let amount = product.suggestedPrice.amount {
          Text(product.suggestedPrice.currency.map { amount.formatted(.currency(code: $0)) } ?? amount.formatted())
            .font(.system(size: 22, weight: .semibold)).foregroundStyle(NativeCaptureStyle.primary)
            .textSelection(.enabled)
        }
      }
      if !summary.isEmpty {
        Text(summary).font(.system(size: 14)).foregroundStyle(NativeCaptureStyle.muted)
      }
    }
    .padding(.bottom, 8)
  }

  @ViewBuilder private func details(_ product: CaptureRecognizedProduct) -> some View {
    let attributes = product.attributes.compactMap { attribute -> (String, String)? in
      switch attribute.value {
      case .text(let text): return text.isEmpty ? nil : (attribute.name, text)
      case .number(let number): return (attribute.name, number.formatted())
      case .boolean(let value): return (attribute.name, captureText(value ? "capture.result.yes" : "capture.result.no"))
      case .null: return nil
      }
    }
    if !attributes.isEmpty {
      resultCard {
        detailHeading("capture.result.attributes", .check)
        ForEach(attributes.indices, id: \.self) { index in
          if index > 0 { Divider() }
          factRow(attributes[index].0, attributes[index].1)
        }
      }
    }
    let sections: [(String, NativeCaptureGlyph, [String])] = [
      ("capture.result.defects", .alert, product.defects),
      ("capture.result.transcript", .reader, product.transcript.map { [$0] } ?? []),
    ]
    ForEach(sections.indices, id: \.self) { index in
      let (title, icon, lines) = sections[index]
      if !lines.isEmpty {
        resultCard {
          detailHeading(title, icon)
          ForEach(lines.indices, id: \.self) { line in
            Text(lines[line]).font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
          }
        }
      }
    }
  }

  private func detailHeading(_ key: String, _ icon: NativeCaptureGlyph) -> some View {
    HStack(spacing: 10) {
      NativeCaptureIcon(glyph: icon, size: 17, color: NativeCaptureStyle.primary)
        .frame(width: 32, height: 32)
        .background(NativeCaptureStyle.primaryTint, in: RoundedRectangle(cornerRadius: 10))
      Text(captureText(key)).font(.system(size: 16, weight: .semibold)).accessibilityAddTraits(.isHeader)
    }
  }

  private func factRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(label).font(.system(size: 13)).foregroundStyle(NativeCaptureStyle.muted)
      Spacer()
      Text(value).font(.system(size: 14, weight: .medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
    }
  }

  private func resultCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 10, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
      .background(.white, in: RoundedRectangle(cornerRadius: 20))
      .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(NativeCaptureStyle.border))
  }
}

@MainActor
final class NativeCaptureResultImageCache {
  private let images = NSCache<NSUUID, UIImage>()
  private var downloads: [UUID: Task<UIImage?, Never>] = [:]

  init() {
    images.totalCostLimit = 48 * 1024 * 1024
  }

  func image(for media: UUID) -> UIImage? {
    images.object(forKey: media as NSUUID)
  }

  func load(_ media: UUID, using resolveURL: @escaping (UUID) async -> URL?) async -> UIImage? {
    if let image = image(for: media) { return image }
    if let download = downloads[media] { return await download.value }
    let download = Task { await Self.download(media, using: resolveURL) }
    downloads[media] = download
    let image = await download.value
    if let image {
      let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
      images.setObject(image, forKey: media as NSUUID, cost: cost)
    }
    downloads[media] = nil
    return image
  }

  static func download(_ media: UUID, using resolveURL: (UUID) async -> URL?) async -> UIImage? {
    guard let url = await resolveURL(media), !Task.isCancelled else { return nil }
    do {
      let (data, response) = try await URLSession.shared.data(from: url)
      guard let response = response as? HTTPURLResponse,
            (200..<300).contains(response.statusCode) else { return nil }
      return UIImage(data: data)
    } catch {
      return nil
    }
  }
}

struct NativeCaptureResultImage: View {
  @Environment(\.captureLocalization) private var captureText
  let media: UUID
  let size: CGFloat?
  let load: (UUID) async -> URL?
  var backdrop = true
  var cache: NativeCaptureResultImageCache? = nil
  @State private var result: (media: UUID, image: UIImage?)?
  @State private var attempt = 0

  var body: some View {
    let currentResult = result?.media == media ? result : nil
    Color.clear
      .overlay {
        if let photo = currentResult?.image ?? cache?.image(for: media) {
          let image = Image(uiImage: photo)
          image.resizable().aspectRatio(contentMode: size == nil ? .fit : .fill)
            .background {
              if size == nil && backdrop {
                GeometryReader { geometry in
                  image.resizable().scaledToFill()
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .scaleEffect(1.08).blur(radius: 24)
                    .overlay(NativeCaptureStyle.primary.opacity(0.12))
                }
              }
            }
        } else if currentResult != nil {
          fallback
        } else {
          ProgressView().tint(NativeCaptureStyle.primary)
        }
      }
      .frame(width: size, height: size)
      .background(backdrop ? NativeCaptureStyle.primaryTint : .clear)
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .task(id: "\(media)-\(attempt)") {
        if result?.media == media {
          if result?.image != nil { return }
          result = nil
        }
        let image: UIImage?
        if let cache {
          image = await cache.load(media, using: load)
        } else {
          image = await NativeCaptureResultImageCache.download(media, using: load)
        }
        if !Task.isCancelled { result = (media, image) }
      }
  }

  private var fallback: some View {
    VStack(spacing: 8) {
      NativeCaptureIcon(glyph: .image, size: size == nil ? 32 : 20, color: NativeCaptureStyle.muted)
      if size == nil {
        Text(captureText("capture.result.imageUnavailable")).font(.system(size: 13)).foregroundStyle(NativeCaptureStyle.muted)
        Button(captureText("capture.retry")) { attempt += 1 }
          .font(.system(size: 14, weight: .semibold)).foregroundStyle(NativeCaptureStyle.primary)
          .frame(minHeight: 44)
      }
    }
  }
}

private extension CaptureProductResult {
  var itemId: UUID {
    switch self {
    case .completed(let product): return product.id
    case .failed(let id, _): return id
    }
  }
  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
  func title(number: Int, localization: CaptureLocalization) -> String {
    if case .completed(let item) = self {
      if let explicit = item.title?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty { return explicit }
      let fallback = [item.product.brand, item.product.model, item.product.variant].compactMap { $0 }.joined(separator: " ")
      if !fallback.isEmpty { return fallback }
    }
    return localization.format("capture.result.item", number)
  }
}

private extension CaptureRecognizedProduct {
  var approvedImage: UUID? { coverMediaId ?? media.first(where: { $0.isCover == true })?.id ?? media.first?.id }
}
