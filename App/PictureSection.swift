import ImageIO
import ImagePlayground
import StoryEngine
import SwiftUI

/// "Draw" for a scene: generates pictures from its text and shows them as a strip of variants to pick from.
struct PictureSection: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    let index: Int
    let scene: StoryScene

    private var job: StudioModel.PictureJob? { model.pictureJobs[scene.id] }
    private var pending: Int { job.map { max($0.expected - $0.received, 0) } ?? 0 }
    private var isWithApple: Bool { model.pictureQueue.contains(scene: scene.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "paintbrush.pointed").foregroundStyle(.orange)
                if scene.isPlaceholder {
                    Text("Needs a picture")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(.orange.opacity(0.18)))
                        .foregroundStyle(.orange)
                }
                Spacer()
                if job != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { model.cancelPictures(forScene: index) }
                } else if isWithApple {
                    Text(model.pictureQueue.current?.sceneID == scene.id ? "In Apple's window" : "Waiting for Apple's window")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button(scene.isPlaceholder ? "Draw" : "Redraw", systemImage: "paintbrush") {
                        model.drawPictures(forScene: index)
                    }
                    // Stays enabled without text: pressing it says to write the scene text first.
                    .disabled(!model.isReady || (model.drawsWithApple && !supportsImagePlayground))
                    .help(drawHelp)
                }
            }
            .font(.callout)

            HStack(alignment: .top) {
                Image(systemName: "text.below.photo").foregroundStyle(.orange)
                TextField("Draw: what the picture shows (empty = from the scene text)", text: Binding(
                    get: { scene.picturePrompt }, set: { model.setPicturePrompt($0, forScene: index) }
                ), axis: .vertical)
                .lineLimit(1...4)
                .help("Your own description for Draw and Image Playground, e.g. “a fox with nine fiery tails steps out of an ancient gate”. Any language.")
            }
            .font(.callout)

            if let status = job?.status {
                Text(status)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if !scene.variants.isEmpty || pending > 0 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(scene.variants, id: \.self) { url in
                            VariantTile(url: url, isSelected: url == scene.imageURL) {
                                model.selectVariant(url, forScene: index)
                            }
                            .transition(.scale(scale: 0.6).combined(with: .opacity))
                        }
                        ForEach(0..<pending, id: \.self) { _ in
                            ShimmerTile()
                        }
                    }
                    .padding(.vertical, 3)
                    .padding(.horizontal, 2)
                }
            }
        }
    }

    private var drawHelp: String {
        guard model.drawsWithApple else {
            return "Draw \(model.animation.variantCount) pictures from the scene text with \(model.animation.pictureKind.title)"
        }
        guard supportsImagePlayground else { return "Image Playground needs Apple Intelligence turned on" }
        return scene.isPlaceholder
            ? "Open Apple's Image Playground with the scene's description, the story's hero and style"
            : "Open Apple's Image Playground with this picture, to draw it again or change it there"
    }
}

private struct VariantTile: View {
    let url: URL
    let isSelected: Bool
    let action: () -> Void
    @State private var image: CGImage?
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                }
            }
            .frame(width: 72, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isSelected ? Color.accentColor : .white.opacity(isHovered ? 0.5 : 0),
                                  lineWidth: isSelected ? 2.5 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(2)
                }
            }
            .scaleEffect(isHovered && !isSelected ? 1.05 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(.snappy) { isHovered = hovering } }
        .help(url.lastPathComponent)
        .task(id: url) {
            let loaded = await Thumbnails.shared.image(for: url)
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }
}

/// A tile that breathes while its picture is still being drawn.
private struct ShimmerTile: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 5)
            .fill(LinearGradient(colors: [.purple.opacity(0.35), .orange.opacity(0.35)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 72, height: 48)
            .overlay { Image(systemName: "sparkles").foregroundStyle(.white.opacity(0.8)) }
            .phaseAnimator([0.45, 1.0]) { tile, opacity in
                tile.opacity(opacity)
            } animation: { _ in .easeInOut(duration: 0.9) }
    }
}

/// Small thumbnails for the variant strip, decoded off the main thread and kept in memory.
actor Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSURL, CGImage>()

    func image(for url: URL) async -> CGImage? {
        if let cached = cache.object(forKey: url as NSURL) { return cached }
        let image = await Task.detached(priority: .utility) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 200,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }
}
