import ImageIO
import ImagePlayground
import StoryEngine
import SwiftUI

/// "Draw" for a scene: generates pictures from its text and shows them as a strip of variants to pick from.
struct PictureSection: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.supportsImagePlayground) private var supportsImagePlayground
    @State private var showsPlayground = false
    @State private var playgroundInput: PlaygroundInput?
    let index: Int
    let scene: StoryScene

    private var job: StudioModel.PictureJob? { model.pictureJobs[scene.id] }
    private var pending: Int { job.map { max($0.expected - $0.received, 0) } ?? 0 }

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
                } else {
                    Button(scene.isPlaceholder ? "Draw" : "Redraw", systemImage: "paintbrush") {
                        model.drawPictures(forScene: index)
                    }
                    // Stays enabled without text: pressing it says to write the scene text first.
                    .disabled(!model.isReady)
                    .help("Draw \(model.animation.variantCount) pictures from the scene text with \(model.animation.pictureKind.title)")

                    Button("Image Playground…", systemImage: "sparkles.rectangle.stack") { openPlayground() }
                        .labelStyle(.iconOnly)
                        .disabled(!supportsImagePlayground || !model.isReady)
                        .help(supportsImagePlayground
                              ? "Open Image Playground to try ideas by hand"
                              : "Image Playground needs Apple Intelligence turned on")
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
        .onChange(of: model.playgroundFallback) { _, id in
            guard id == scene.id else { return }
            model.playgroundFallback = nil
            openPlayground()
        }
        .onAppear {
            guard model.playgroundFallback == scene.id else { return }
            model.playgroundFallback = nil
            openPlayground()
        }
        .modifier(PlaygroundSheet(isPresented: $showsPlayground, input: playgroundInput,
                                  styleHint: model.animation.styleHint) { url in
            model.addPlaygroundResult(url, forScene: index)
        })
    }

    /// Translates the text and checks the picture first, so the sheet gets nothing it would fail on.
    private func openPlayground() {
        let description = scene.picturePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = description.isEmpty ? scene.text.trimmingCharacters(in: .whitespacesAndNewlines) : description
        let reference = scene.isPlaceholder ? nil : scene.imageURL
        let title = model.project?.title
        Task {
            playgroundInput = await PlaygroundInput.prepare(text: text, title: title, reference: reference,
                                                            addSlideText: description.isEmpty)
            showsPlayground = true
        }
    }
}

/// The interactive Image Playground sheet, seeded with the scene text (in a language it reads) and,
/// unless it is a slide full of text, the scene picture.
private struct PlaygroundSheet: ViewModifier {
    @Binding var isPresented: Bool
    let input: PlaygroundInput?
    let styleHint: String
    let onImage: (URL) -> Void

    private var concepts: [ImagePlaygroundConcept] {
        var concepts: [ImagePlaygroundConcept] = []
        // Untranslated text would only make the sheet fail; it opens empty for typing instead.
        if let input, !input.text.isEmpty, !input.untranslated {
            concepts.append(.extracted(from: input.text, title: input.title))
        }
        if !styleHint.isEmpty { concepts.append(.text(styleHint)) }
        return concepts
    }

    func body(content: Content) -> some View {
        if let reference = input?.reference {
            content.imagePlaygroundSheet(isPresented: $isPresented, concepts: concepts,
                                         sourceImageURL: reference, onCompletion: onImage)
        } else {
            content.imagePlaygroundSheet(isPresented: $isPresented, concepts: concepts,
                                         sourceImage: nil, onCompletion: onImage)
        }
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
