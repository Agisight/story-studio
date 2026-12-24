import AVFoundation
import StoryEngine
import SwiftUI

struct SceneListView: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        if let project = model.project {
            let timeline = model.timeline
            List {
                ForEach(Array(project.scenes.enumerated()), id: \.element.id) { index, scene in
                    SceneRow(index: index, scene: scene,
                             prepared: index < model.prepared.count ? model.prepared[index] : nil,
                             timing: timeline?.scenes[index],
                             isLast: index == project.scenes.count - 1,
                             isSelected: scene.id == model.selectedSceneID)
                }
            }
            .overlay {
                if model.isLoading { ProgressView("Finding the main subject…") }
            }
        } else {
            Text("No story yet")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private enum SceneTab: Hashable {
    case picture, motion
}

/// A scene's problem, inside the scene it belongs to.
private struct SceneErrorView: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(.orange.opacity(0.12)))
    }
}

private struct SceneRow: View {
    @Environment(StudioModel.self) private var model
    let index: Int
    let scene: StoryScene
    let prepared: PreparedScene?
    let timing: TimelineScene?
    let isLast: Bool
    let isSelected: Bool
    @State private var chosenTab: SceneTab?

    /// A scene with a clip opens on Motion, any other on Picture, until the user picks.
    private var tab: SceneTab { chosenTab ?? (scene.clip != nil ? .motion : .picture) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                thumbnail
                    .frame(width: 120, height: 80)
                    .contentShape(Rectangle())
                    .onTapGesture { model.select(index) }
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Scene \(index + 1)").font(.headline)
                        SceneSoundButton(target: .scene(scene.id), title: "Sounds for Scene \(index + 1)",
                                         sounds: scene.sounds)
                            .font(.caption)
                        Spacer()
                        if let timing {
                            Text(String(format: "%.1f s", timing.duration))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    TextField("Scene text: subtitle and narration", text: Binding(get: { scene.text },
                                                             set: { model.setText($0, forScene: index) }),
                              axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.plain)
                }
            }
            Picker("Scene", selection: Binding(get: { tab }, set: { chosenTab = $0 })) {
                Text(model.isDrawing(index) ? "Picture ·" : "Picture").tag(SceneTab.picture)
                Text(model.isGenerating(index) ? "Motion ·" : "Motion").tag(SceneTab.motion)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Picture: draw or pick the picture. Motion: Living picture or an animated clip. A dot means it is working.")

            switch tab {
            case .picture: PictureSection(index: index, scene: scene)
            case .motion: AnimationSection(index: index, scene: scene, isLast: isLast)
            }

            if let error = model.sceneErrors[scene.id] {
                SceneErrorView(message: error) { model.sceneErrors[scene.id] = nil }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(isSelected ? Color.accentColor.opacity(0.12) : .clear))
        .onChange(of: model.pictureQueue.current?.sceneID) { _, id in
            if id == scene.id { chosenTab = .picture }
        }
        .contextMenu {
            Button("Add Scene After", systemImage: "plus") { model.addScene(after: index) }
            Button("Draw Pictures", systemImage: "paintbrush") { model.drawPictures(forScene: index) }
                .disabled(model.isDrawing(index) || scene.text.isEmpty)
            Divider()
            Button("Delete Scene", systemImage: "trash", role: .destructive) { model.removeScene(index) }
                .disabled((model.project?.scenes.count ?? 0) < 2)
        }
    }

    @ViewBuilder
    private var thumbnail: some View {
        if let prepared {
            Image(decorative: prepared.thumbnail, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .overlay { FocusOverlay(focus: prepared.focus) }
                .overlay {
                    if model.isDrawing(index) && scene.isPlaceholder {
                        ProgressView().controlSize(.small)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .id(scene.imageURL)
                .transition(.opacity)
                .help("Click to edit the framing. Yellow box: where Vision sees the main subject.")
        } else {
            RoundedRectangle(cornerRadius: 6).fill(.quaternary)
        }
    }
}

/// Prompt, "Generate" and the generated clip, right under the picture.
private struct AnimationSection: View {
    @Environment(StudioModel.self) private var model
    let index: Int
    let scene: StoryScene
    let isLast: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle(isOn: Binding(get: { scene.isLive }, set: { model.setLive($0, forScene: index) })) {
                    Label("Living picture", systemImage: "figure.walk.motion")
                }
                .help("The main subject is cut out and gently moves in front of the background, with a light glint. A picture without one, like a slide, moves gently as a whole and its text stays sharp. Instant, no AI, no download.")
                .disabled(!model.isReady || scene.isPlaceholder)
                if model.findingSubject.contains(scene.id) {
                    ProgressView().controlSize(.small)
                    Text("Finding the subject…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .font(.callout)

            HStack(alignment: .top) {
                Image(systemName: "wand.and.stars").foregroundStyle(.purple)
                TextField("Animate: what happens (empty = gentle natural motion)", text: Binding(
                    get: { scene.prompt }, set: { model.setPrompt($0, forScene: index) }
                ), axis: .vertical)
                .lineLimit(1...4)
            }

            HStack {
                Toggle("End on next picture", isOn: Binding(
                    get: { scene.endImageURL != nil },
                    set: { model.setEndsOnNextPicture($0, forScene: index) }
                ))
                .disabled(isLast || !model.animation.supportsEndFrame)
                .help(model.animation.supportsEndFrame
                      ? "Start on this picture and finish on the next one"
                      : "The selected generator can't take an end frame")
                Spacer()
                if model.isGenerating(index) {
                    Button("Cancel") { model.cancelAnimation(forScene: index) }
                } else {
                    Button(scene.clip == nil ? "Generate" : "Regenerate", systemImage: "sparkles") {
                        model.generateAnimation(forScene: index)
                    }
                    .disabled(!model.isReady || scene.isPlaceholder)
                    .help(scene.isPlaceholder
                          ? "Draw a picture first: the clip is animated from it"
                          : "Animate this picture into a clip with \(model.animation.kind.title)")
                }
            }
            .font(.callout)

            if let progress = model.generationStatus[scene.id] {
                GenerationProgressView(progress: progress,
                                       download: progress.phase == .downloading ? model.downloadMeter.summary : nil,
                                       downloadFraction: progress.phase == .downloading ? model.downloadMeter.fraction : nil)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let clip = scene.clip {
                VStack(alignment: .leading, spacing: 4) {
                    LoopingClipView(url: clip.url)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .background(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    HStack {
                        Toggle("Use in video", isOn: Binding(
                            get: { scene.useClip }, set: { model.setUseClip($0, forScene: index) }
                        ))
                        Spacer()
                        Text(String(format: "%.1f s · %@", clip.duration, clip.url.lastPathComponent))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// Vision rects are normalized with origin at bottom-left; SwiftUI's origin is top-left.
private struct FocusOverlay: View {
    let focus: CGRect?

    var body: some View {
        GeometryReader { geometry in
            if let focus {
                Rectangle()
                    .stroke(.yellow, lineWidth: 2)
                    .frame(width: focus.width * geometry.size.width, height: focus.height * geometry.size.height)
                    .position(x: focus.midX * geometry.size.width, y: (1 - focus.midY) * geometry.size.height)
            }
        }
    }
}

/// Muted, looping clip preview.
struct LoopingClipView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> LoopingPlayerView {
        LoopingPlayerView()
    }

    func updateNSView(_ view: LoopingPlayerView, context: Context) {
        view.load(url)
    }
}

final class LoopingPlayerView: NSView {
    private let player = AVQueuePlayer()
    private let playerLayer = AVPlayerLayer()
    private var looper: AVPlayerLooper?
    private var url: URL?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        layer?.addSublayer(playerLayer)
        player.isMuted = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layout() {
        super.layout()
        playerLayer.frame = bounds
    }

    func load(_ url: URL) {
        guard url != self.url else { return }
        self.url = url
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        player.play()
    }
}

/// Phase, a real bar when the tool reports one, time spent and time left.
struct GenerationProgressView: View {
    let progress: GenerationProgress
    /// "3.2 GB downloaded · 28 MB/s" while the model downloads.
    var download: String?
    var downloadFraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .foregroundStyle(.purple)
                    .symbolEffect(.pulse, options: .repeating)
                Text(progress.phase.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                TimelineView(.periodic(from: progress.started, by: 1)) { context in
                    Text(Self.clock(context.date.timeIntervalSince(progress.started)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            if let fraction = downloadFraction ?? progress.fraction {
                ProgressView(value: fraction)
                    .animation(.smooth, value: fraction)
            } else {
                ProgressView().progressViewStyle(.linear)
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.purple.opacity(0.08)))
        .animation(.smooth, value: progress.phase)
    }

    private var icon: String {
        switch progress.phase {
        case .starting, .loading: "cpu"
        case .uploading: "icloud.and.arrow.up"
        case .downloading: "arrow.down.circle"
        case .generating: "sparkles"
        case .decoding: "film"
        case .saving: "square.and.arrow.down"
        }
    }

    private var caption: String {
        var parts: [String] = []
        if let download {
            parts.append(download)
            if let detail = progress.detail { parts.append("\(detail) files") }
            return parts.joined(separator: " · ")
        }
        if let detail = progress.detail {
            let counts = detail.split(separator: "/")
            // While generating, the counter is diffusion steps: each step refines the whole clip once.
            parts.append(progress.phase == .generating && counts.count == 2 ? "step \(counts[0]) of \(counts[1])" : detail)
        } else if let fraction = progress.fraction {
            parts.append("\(Int(fraction * 100))%")
        }
        if let remaining = progress.remaining {
            parts.append("about \(Self.clock(remaining)) left")
        } else if progress.phase == .downloading {
            parts.append("only the first time, resumes if stopped")
        } else if progress.fraction == nil {
            parts.append("this step doesn't report its progress")
        }
        return parts.joined(separator: " · ")
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds), 0)
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
