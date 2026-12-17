import PhotosUI
import SwiftUI
import UIKit

struct NativeReviewPhoto: Identifiable {
  let id: UUID
  var image: UIImage?
}

struct NativeCaptureResultGallery: View {
  @Environment(\.captureLocalization) private var captureText
  @Binding var photos: [NativeReviewPhoto]
  let loadMedia: ((UUID) async -> URL?)?
  @State private var imageCache = NativeCaptureResultImageCache()
  @State private var selected: UUID?
  @State private var viewing = false
  @State private var picked: [PhotosPickerItem] = []
  @State private var importing = false
  @State private var importFailed = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private let tileSize: CGFloat = 96
  private var index: Int { photos.firstIndex { $0.id == selected } ?? 0 }
  private var selection: Binding<UUID?> {
    Binding(get: { photos.indices.contains(index) ? photos[index].id : nil }, set: { selected = $0 })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(captureText("capture.result.photos")).font(.system(size: 16, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      if !photos.isEmpty {
        preview
      } else {
        Text(captureText("capture.result.noImages"))
          .font(.system(size: 13)).foregroundStyle(NativeCaptureStyle.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(.white, in: RoundedRectangle(cornerRadius: 16))
          .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(NativeCaptureStyle.border))
      }
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 4) {
          addButton
          ForEach(Array(photos.enumerated()), id: \.element.id) { offset, photo in
            thumbnail(photo, at: offset)
          }
        }
        .padding(2)
      }
      if photos.count > 1 { hint("capture.result.photo.dragHint") }
      if importFailed { hint("capture.result.photo.addFailed") }
    }
    .task(id: picked) {
      guard !picked.isEmpty else { return }
      importing = true
      importFailed = false
      defer { importing = false }
      var added: [NativeReviewPhoto] = []
      for item in picked {
        guard !Task.isCancelled else { return }
        if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
          added.append(NativeReviewPhoto(id: UUID(), image: image))
        } else {
          importFailed = true
        }
      }
      guard !Task.isCancelled else { return }
      photos.append(contentsOf: added)
      picked = []
    }
    .fullScreenCover(isPresented: $viewing) { viewer }
  }

  private var addButton: some View {
    PhotosPicker(selection: $picked, maxSelectionCount: 10, matching: .images) {
      VStack(spacing: 8) {
        if importing { ProgressView().tint(NativeCaptureStyle.primary) }
        else { NativeCaptureIcon(glyph: .add, size: 28, color: NativeCaptureStyle.soft) }
        hint("capture.result.photo.add").multilineTextAlignment(.center)
      }
      .frame(width: tileSize, height: tileSize)
      .background(NativeCaptureStyle.canvas, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(NativeCaptureStyle.soft, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }
    .buttonStyle(NativeCapturePressStyle())
    .disabled(importing)
  }

  private var preview: some View {
    TabView(selection: selection) {
      ForEach(photos) { photo in
        image(photo)
          .contentShape(Rectangle())
          .onTapGesture { viewing = true }
          .accessibilityAction(named: Text(captureText("capture.result.photo.open"))) { viewing = true }
          .tag(Optional(photo.id))
      }
    }
    .tabViewStyle(.page(indexDisplayMode: .never))
    .frame(height: max(230, min(350, UIScreen.main.bounds.height * 0.4)))
    .frame(maxWidth: .infinity)
    .background(NativeCaptureStyle.primaryTint)
    .clipShape(RoundedRectangle(cornerRadius: 16))
    .overlay(alignment: .top) {
      HStack {
        action(.bookmark, label: index == 0 ? "capture.result.photo.cover" : "capture.result.photo.makeCover",
               showsLabel: index != 0) { move(from: index, to: 0) }
          .disabled(index == 0)
        Spacer()
        action(.trash, label: "capture.result.photo.remove", color: NativeCaptureStyle.danger) {
          guard photos.count > 1 else { return }
          let removed = index
          var next = photos
          next.remove(at: removed)
          selected = next[min(removed, next.count - 1)].id
          photos = next
        }
        .disabled(photos.count <= 1)
      }
      .padding(8)
    }
    .overlay(alignment: .bottomTrailing) {
      counter.padding(8).allowsHitTesting(false).accessibilityHidden(true)
    }
  }

  private func thumbnail(_ photo: NativeReviewPhoto, at offset: Int) -> some View {
    Button { selected = photo.id } label: {
      image(photo, size: tileSize)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(index == offset ? NativeCaptureStyle.primary : NativeCaptureStyle.border, lineWidth: 2))
    }
    .buttonStyle(NativeCapturePressStyle())
    .accessibilityLabel(Text("\(offset + 1) / \(photos.count)"))
    .accessibilityAddTraits(offset == index ? .isSelected : [])
    .overlay(alignment: .bottomLeading) {
      if offset == 0 {
        marker(.bookmark, color: .white, background: NativeCaptureStyle.primary)
          .padding(4)
          .accessibilityLabel(captureText("capture.result.photo.cover"))
      }
    }
    .overlay(alignment: .bottomTrailing) {
      Button { selected = photo.id; viewing = true } label: {
        marker(.search).padding(4).frame(width: 44, height: 44, alignment: .bottomTrailing)
          .contentShape(Rectangle())
      }
      .buttonStyle(NativeCapturePressStyle())
      .accessibilityLabel(captureText("capture.result.photo.open"))
    }
    .overlay(alignment: .topTrailing) {
      if photos.count > 1 {
        marker(.reorder).padding(4).frame(width: 44, height: 44, alignment: .topTrailing)
          .contentShape(Rectangle())
          .draggable(photo.id.uuidString)
          .accessibilityLabel(captureText("capture.result.photo.move"))
          .accessibilityValue(Text("\(offset + 1) / \(photos.count)"))
          .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: move(from: offset, to: offset + 1)
            case .decrement: move(from: offset, to: offset - 1)
            @unknown default: break
            }
          }
      }
    }
    .dropDestination(for: String.self) { values, _ in
      guard let id = values.first.flatMap(UUID.init(uuidString:)),
            let source = photos.firstIndex(where: { $0.id == id }), source != offset else { return false }
      move(from: source, to: offset)
      return true
    }
  }

  @ViewBuilder private func image(_ photo: NativeReviewPhoto, size: CGFloat? = nil, backdrop: Bool = true) -> some View {
    if let local = photo.image {
      Color.clear.overlay {
        Image(uiImage: local).resizable().aspectRatio(contentMode: size == nil ? .fit : .fill)
      }
      .frame(width: size, height: size)
      .clipped()
    } else if let loadMedia {
      NativeCaptureResultImage(media: photo.id, size: size, load: loadMedia, backdrop: backdrop, cache: imageCache)
    } else {
      NativeCaptureIcon(glyph: .image, size: 24, color: NativeCaptureStyle.muted)
        .frame(width: size, height: size)
    }
  }

  private var viewer: some View {
    VStack(spacing: 0) {
      HStack {
        counter
        Spacer()
        action(.close, label: "capture.close") { viewing = false }
      }
      .padding(.horizontal, 16)
      TabView(selection: selection) {
        ForEach(photos) { photo in
          NativeReviewZoom { image(photo, backdrop: false) }.tag(Optional(photo.id))
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
    }
    .background { Color.black.ignoresSafeArea() }
  }

  private var counter: some View {
    Text("\(index + 1)/\(photos.count)").font(.system(size: 12))
      .foregroundStyle(.white)
      .padding(.horizontal, 9).padding(.vertical, 4)
      .background(.black.opacity(0.6), in: Capsule())
  }

  private func action(_ glyph: NativeCaptureGlyph, label: String, color: Color = NativeCaptureStyle.primary,
                      showsLabel: Bool = false, perform: @escaping () -> Void) -> some View {
    Button(action: perform) {
      HStack(spacing: 6) {
        NativeCaptureIcon(glyph: glyph, size: 18, color: color)
        if showsLabel {
          Text(captureText(label)).font(.system(size: 12, weight: .semibold)).foregroundStyle(color).lineLimit(1)
        }
      }
      .padding(.horizontal, showsLabel ? 12 : 0)
      .frame(minWidth: 44, minHeight: 44)
      .background(.white.opacity(0.95), in: RoundedRectangle(cornerRadius: 12))
      .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(NativeCaptureStyle.border))
    }
    .buttonStyle(NativeCapturePressStyle())
    .accessibilityLabel(captureText(label))
  }

  private func marker(_ glyph: NativeCaptureGlyph, color: Color = NativeCaptureStyle.primary, background: Color = .white) -> some View {
    NativeCaptureIcon(glyph: glyph, size: 13, color: color)
      .frame(width: 24, height: 24)
      .background(background.opacity(0.95), in: Circle())
  }

  private func hint(_ key: String) -> some View {
    Text(captureText(key)).font(.system(size: 11)).foregroundStyle(NativeCaptureStyle.muted)
      .padding(.horizontal, 6)
  }

  private func move(from: Int, to: Int) {
    guard photos.indices.contains(from), photos.indices.contains(to), from != to else { return }
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
      let active = photos[index].id
      var next = photos
      let photo = next.remove(at: from)
      next.insert(photo, at: to)
      selected = active
      photos = next
    }
  }
}

private struct NativeReviewZoom<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var scale: CGFloat = 1
  @GestureState private var pinch: CGFloat = 1

  var body: some View {
    content()
      .scaleEffect(max(1, min(3, scale * pinch)))
      .gesture(MagnificationGesture()
        .updating($pinch) { value, state, _ in state = value }
        .onEnded { scale = max(1, min(3, scale * $0)) })
      .onTapGesture(count: 2) { scale = scale > 1 ? 1 : 2 }
      .clipped()
  }
}
