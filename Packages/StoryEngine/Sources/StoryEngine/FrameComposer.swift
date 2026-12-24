import CoreImage
import CoreImage.CIFilterBuiltins

/// Builds the output frame for any moment of the story: camera move, emoji, transition, subtitles.
/// Used both for export and for the preview in the app.
/// Not thread-safe: use one composer from one thread or serial queue at a time.
public final class FrameComposer: @unchecked Sendable {
    public let format: OutputFormat
    public let timeline: Timeline

    private let stills: [CIImage]
    private let stillSizes: [CGSize]
    private let clips: [ClipFrames?]
    private let paths: [CameraPath]
    private let subjects: [SubjectLayer?]
    private let live: [Bool]
    private let stickers: [[SceneSticker]]
    private let canvas: CGRect
    private let black: CIImage
    private let subtitles: SubtitleRenderer?
    private var cueImages: [Int: CIImage] = [:]

    public init(project: StoryProject, prepared: [PreparedScene], format: OutputFormat, settings: RenderSettings) {
        precondition(prepared.count == project.scenes.count, "Prepare every scene before composing frames")
        let timeline = Timeline(project: project, settings: settings)
        let canvas = CGRect(origin: .zero, size: format.size)
        self.format = format
        self.timeline = timeline
        self.canvas = canvas
        black = CIImage(color: .black).cropped(to: canvas)
        stills = prepared.map { CIImage(cgImage: $0.image) }
        stillSizes = prepared.map(\.pixelSize)
        clips = zip(project.scenes, prepared).map { scene, prepared in
            guard let active = scene.activeClip, let clip = prepared.clip, clip.url == active.url else { return nil }
            return ClipFrames(clip: clip)
        }
        subjects = zip(project.scenes, prepared).map { scene, prepared in scene.isLive ? prepared.subject : nil }
        live = project.scenes.map { $0.isLive && !$0.isPlaceholder }
        stickers = project.scenes.map(\.stickers)
        paths = project.scenes.indices.map { index in
            CameraPlanner.normalizedPath(imageSize: prepared[index].pixelSize, aspect: format.aspect,
                                         focus: prepared[index].focus, move: timeline.scenes[index].camera,
                                         framing: project.scenes[index].framing[format])
        }
        subtitles = settings.burnInSubtitles ? SubtitleRenderer(canvas: format.size) : nil
    }

    public func image(at time: Double) -> CIImage {
        guard !stills.isEmpty else { return black }
        let t = min(max(time, 0), timeline.duration)
        let index = timeline.sceneIndex(at: t)
        let scene = timeline.scenes[index]

        var frame: CIImage
        if index > 0, scene.transitionDuration > 0, t < scene.start + scene.transitionDuration {
            let progress = (t - scene.start) / scene.transitionDuration
            frame = transition(scene.transition, from: sceneImage(index - 1, at: t),
                               to: sceneImage(index, at: t), progress: progress)
        } else {
            frame = sceneImage(index, at: t)
        }
        frame = frame.composited(over: black)

        if let subtitle = subtitleImage(at: t) {
            frame = subtitle.composited(over: frame)
        }
        return frame.cropped(to: canvas)
    }

    /// `scale` below 1 renders a smaller preview, e.g. 0.5 during playback.
    public func cgImage(at time: Double, context: CIContext, scale: CGFloat = 1) -> CGImage? {
        guard scale < 1 else { return context.createCGImage(image(at: time), from: canvas) }
        let small = image(at: time).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return context.createCGImage(small, from: CGRect(x: 0, y: 0, width: (canvas.width * scale).rounded(),
                                                         height: (canvas.height * scale).rounded()))
    }

    /// The scene's picture with its emoji on top: they belong to the scene, so they leave with it in a transition.
    private func sceneImage(_ index: Int, at time: Double) -> CIImage {
        let picture = pictureImage(index, at: time)
        guard !stickers[index].isEmpty else { return picture }
        let scene = timeline.scenes[index]
        return StickerRenderer.compose(stickers[index], over: picture, canvas: canvas,
                                       progress: (time - scene.start) / scene.duration)
    }

    private func pictureImage(_ index: Int, at time: Double) -> CIImage {
        let scene = timeline.scenes[index]
        let local = time - scene.start
        let source: CIImage
        let size: CGSize
        if let clip = clips[index] {
            // The clip plays from the scene start and holds its last frame if the scene is longer.
            source = clip.image(at: local)
            size = clip.size
        } else {
            source = stills[index]
            size = stillSizes[index]
        }

        let unit = paths[index].rect(at: local / scene.duration)
        let crop = CGRect(x: unit.minX * size.width, y: unit.minY * size.height,
                          width: unit.width * size.width, height: unit.height * size.height)
        let transform = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
            .concatenating(CGAffineTransform(scaleX: canvas.width / crop.width, y: canvas.height / crop.height))
        let background = source.clampedToExtent().transformed(by: transform).cropped(to: canvas)
        guard clips[index] == nil, live[index] else { return background }
        guard let subject = subjects[index] else {
            return LivingPicture.composeWhole(background: background, canvas: canvas, time: local)
        }
        return LivingPicture.compose(background: background, source: source, subject: subject,
                                     sourceSize: size, camera: transform, canvas: canvas,
                                     time: local, progress: local / scene.duration)
    }

    private func transition(_ style: TransitionStyle, from outgoing: CIImage, to incoming: CIImage,
                            progress: Double) -> CIImage {
        let p = min(max(progress, 0), 1)
        switch style {
        case .cut:
            return incoming
        case .crossfade:
            return dissolve(outgoing, incoming, p)
        case .fadeBlack:
            return p < 0.5 ? dissolve(outgoing, black, p * 2) : dissolve(black, incoming, (p - 0.5) * 2)
        case .push:
            let offset = canvas.width * CGFloat(Easing.smooth(p))
            let left = outgoing.transformed(by: CGAffineTransform(translationX: -offset, y: 0))
            let right = incoming.transformed(by: CGAffineTransform(translationX: canvas.width - offset, y: 0))
            return right.composited(over: left)
        }
    }

    private func dissolve(_ from: CIImage, _ to: CIImage, _ time: Double) -> CIImage {
        let filter = CIFilter.dissolveTransition()
        filter.inputImage = from
        filter.targetImage = to
        filter.time = Float(time)
        return filter.outputImage ?? to
    }

    private func subtitleImage(at time: Double) -> CIImage? {
        guard let subtitles, let index = timeline.cueIndex(at: time) else { return nil }
        let cue = timeline.cues[index]
        let image: CIImage
        if let cached = cueImages[index] {
            image = cached
        } else {
            guard let rendered = subtitles.image(for: cue.text) else { return nil }
            cueImages[index] = rendered
            image = rendered
        }

        let fade = 0.15
        let alpha = min(1, (time - cue.start) / fade, (cue.end - time) / fade)
        guard alpha < 1 else { return image }
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        filter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(max(alpha, 0)))
        return filter.outputImage
    }
}
