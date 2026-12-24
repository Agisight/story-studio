import CoreGraphics
import CoreText
import Foundation
import ImageIO
import ImagePlayground
import UniformTypeIdentifiers

/// Text-to-image for a scene: several variants per call, saved as PNG one by one as they are ready.
public struct ImageRequest: Sendable {
    /// The scene text; generators pull the visual concepts out of it.
    public var text: String
    /// Story title, gives the extraction context.
    public var title: String?
    /// Shared look for the whole story, e.g. "watercolor, soft light". Keeps scenes consistent.
    public var styleHint: String
    /// An existing picture to build on (Image Playground only).
    public var reference: URL?
    public var count: Int
    public var outputFolder: URL
    /// Files are named `<baseName>-1.png`, `<baseName>-2.png`…
    public var baseName: String
    /// `text` is the user's own description of the picture, used as written (only translated).
    public var isDescription = false

    public init(text: String, title: String?, styleHint: String, reference: URL?, count: Int,
                outputFolder: URL, baseName: String) {
        self.text = text
        self.title = title
        self.styleHint = styleHint
        self.reference = reference
        self.count = count
        self.outputFolder = outputFolder
        self.baseName = baseName
    }

    func fileURL(_ number: Int) -> URL {
        outputFolder.appendingPathComponent("\(baseName)-\(number).png")
    }
}

public protocol SceneImageGenerator: Sendable {
    /// Calls `onImage` for every saved picture as soon as it exists, so the UI can show it right away.
    func generate(_ request: ImageRequest, onImage: @escaping @Sendable (URL) -> Void,
                  status: @escaping @Sendable (String) -> Void) async throws
}

// MARK: - Apple Image Playground (ImageCreator)

public enum PlaygroundStyle: String, CaseIterable, Identifiable, Sendable {
    case animation, illustration, sketch

    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }

    var value: ImagePlaygroundStyle {
        switch self {
        case .animation: .animation
        case .illustration: .illustration
        case .sketch: .sketch
        }
    }
}

/// Programmatic Image Playground: no sheet, so a whole story can be drawn in one go.
/// One `ImageCreator` is created lazily and reused for every scene.
public final class PlaygroundImageGenerator: SceneImageGenerator, @unchecked Sendable {
    public let style: PlaygroundStyle
    private let lock = NSLock()
    private var creator: ImageCreator?

    public init(style: PlaygroundStyle) {
        self.style = style
    }

    private func sharedCreator() async throws -> ImageCreator {
        if let existing = lock.withLock({ creator }) { return existing }
        let created = try await ImageCreator()
        lock.withLock { creator = created }
        return created
    }

    public func generate(_ request: ImageRequest, onImage: @escaping @Sendable (URL) -> Void,
                         status: @escaping @Sendable (String) -> Void) async throws {
        status("Starting Image Playground…")
        let creator = try await sharedCreator()
        let style = style.value
        guard creator.availableStyles.contains(where: { $0.id == style.id }) else {
            throw AnimationError.notConfigured("Image Playground style “\(self.style.title)” isn't available on this Mac.")
        }

        status("Reading the scene…")
        let input = await PlaygroundInput.prepare(text: request.text, title: request.title, reference: request.reference,
                                                  addSlideText: !request.isDescription)
        if input.untranslated { throw AnimationError.notConfigured(PlaygroundInput.translationHelp) }

        try FileManager.default.createDirectory(at: request.outputFolder, withIntermediateDirectories: true)
        do {
            try await draw(input, request: request, creator: creator, style: style, onImage: onImage, status: status)
        } catch ImageCreator.Error.unsupportedInputImage where input.reference != nil {
            // The picture can't be built on: draw from the text alone.
            var textOnly = input
            textOnly.reference = nil
            try await draw(textOnly, request: request, creator: creator, style: style, onImage: onImage, status: status)
        } catch {
            if let explained = PlaygroundInput.explain(error) { throw AnimationError.notConfigured(explained) }
            throw error
        }
    }

    private func draw(_ input: PlaygroundInput, request: ImageRequest, creator: ImageCreator, style: ImagePlaygroundStyle,
                      onImage: @escaping @Sendable (URL) -> Void, status: @escaping @Sendable (String) -> Void) async throws {
        var concepts: [ImagePlaygroundConcept] = [.extracted(from: input.text, title: input.title)]
        if !request.styleHint.isEmpty { concepts.append(.text(request.styleHint)) }
        if let reference = input.reference, let concept = ImagePlaygroundConcept.image(reference) {
            concepts.append(concept)
        }
        var number = 0
        status("Drawing \(request.count) variants…")
        for try await created in creator.images(for: concepts, style: style, limit: request.count) {
            number += 1
            let url = request.fileURL(number)
            try PNGFile.write(created.cgImage, to: url)
            onImage(url)
            status("Drew \(number) of \(request.count)")
        }
    }
}

// MARK: - Core ML Stable Diffusion (fully on device)

/// Runs Apple's `StableDiffusionSample` command from https://github.com/apple/ml-stable-diffusion.
/// It is a separate process because that package pins an old swift-transformers that would clash
/// with mlx-swift-lm later. One call loads the model once and draws all variants of a scene.
public struct CoreMLDiffusionGenerator: SceneImageGenerator {
    public var executable: URL
    /// Folder with the compiled `.mlmodelc` files (the `Resources` folder of a converted model).
    public var resources: URL
    public var isXL: Bool
    public var steps: Int
    /// `all`, `cpuAndGPU` or `cpuAndNeuralEngine`.
    public var computeUnits: String

    public init(executable: URL, resources: URL, isXL: Bool = false, steps: Int = 25, computeUnits: String = "cpuAndGPU") {
        self.executable = executable
        self.resources = resources
        self.isXL = isXL
        self.steps = steps
        self.computeUnits = computeUnits
    }

    public func generate(_ request: ImageRequest, onImage: @escaping @Sendable (URL) -> Void,
                         status: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: executable.path) else {
            throw AnimationError.notConfigured("StableDiffusionSample not found at \(executable.path). Set the path in Settings.")
        }
        guard fm.fileExists(atPath: resources.path) else {
            throw AnimationError.notConfigured("Core ML model folder not found at \(resources.path).")
        }

        // CLIP reads about 77 tokens: style first so it survives, then the scene.
        let prompt = [request.styleHint, request.text].filter { !$0.isEmpty }.joined(separator: ", ")
        let scratch = request.outputFolder.appendingPathComponent(".sd-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }

        var arguments = [
            prompt,
            "--resource-path", resources.path,
            "--output-path", scratch.path,
            "--image-count", String(request.count),
            "--step-count", String(steps),
            "--scheduler", "dpmpp",
            "--compute-units", computeUnits,
            "--seed", String(UInt32.random(in: 0...UInt32.max)),
        ]
        if isXL { arguments.append("--xl") }

        status("Loading Core ML model…")
        try await ProcessRunner.run(executable, arguments: arguments, status: status)

        let images = try fm.contentsOfDirectory(at: scratch, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !images.isEmpty else { throw AnimationError.noOutput }
        for (index, image) in images.enumerated() {
            let destination = request.fileURL(index + 1)
            try? fm.removeItem(at: destination)
            try fm.moveItem(at: image, to: destination)
            onImage(destination)
        }
    }
}

// MARK: - Files

enum PNGFile {
    static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw StoryError.unreadableImage(url)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StoryError.unreadableImage(url) }
    }
}

/// Stand-in picture for a scene that only has text: a dark card with the scene number and its first words.
public enum PlaceholderImage {
    public static func write(number: Int, text: String, to url: URL, size: CGSize = CGSize(width: 1920, height: 1080)) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient = CGGradient(colorsSpace: space, colors: [
                  CGColor(red: 0.10, green: 0.11, blue: 0.20, alpha: 1),
                  CGColor(red: 0.24, green: 0.16, blue: 0.34, alpha: 1),
              ] as CFArray, locations: [0, 1])
        else { throw StoryError.unreadableImage(url) }

        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        context.textMatrix = .identity
        draw("Scene \(number)", size: size.height * 0.09, alpha: 0.9, y: size.height * 0.55, in: context, width: size.width)
        let excerpt = text.count > 70 ? String(text.prefix(70)) + "…" : text
        draw(excerpt, size: size.height * 0.035, alpha: 0.6, y: size.height * 0.42, in: context, width: size.width)

        guard let image = context.makeImage() else { throw StoryError.unreadableImage(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PNGFile.write(image, to: url)
    }

    private static func draw(_ text: String, size: CGFloat, alpha: CGFloat, y: CGFloat, in context: CGContext, width: CGFloat) {
        guard !text.isEmpty else { return }
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: alpha),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.textPosition = CGPoint(x: max((width - lineWidth) / 2, width * 0.05), y: y)
        CTLineDraw(line, context)
    }
}
