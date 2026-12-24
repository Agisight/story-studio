import CoreGraphics
import Foundation
import ImageIO
import ImagePlayground
import NaturalLanguage
import Translation
import Vision

/// What Image Playground gets for a scene, made safe for it first:
/// - it understands only some languages (not Russian), so other text is translated to English on device;
/// - it builds on photos and characters, not on slides, so a picture full of text isn't passed as the source.
public struct PlaygroundInput: Sendable, Equatable {
    public var text: String
    public var title: String?
    public var reference: URL?
    /// The text couldn't be put into a language Image Playground reads.
    public var untranslated: Bool

    /// Languages Image Playground reads (Apple Intelligence languages).
    static let understood: Set<String> = ["en", "fr", "de", "it", "pt", "es", "ja", "ko", "zh", "zh-Hans", "zh-Hant"]

    /// `addSlideText`: false when `text` is the user's own description, which is used as written.
    public static func prepare(text: String, title: String?, reference: URL?, addSlideText: Bool = true) async -> PlaygroundInput {
        let image = reference.flatMap(loadImage)
        let found = image.map(recognizeText) ?? []
        let lines = found.map(\.string)
        let isSlide = lines.count >= 4
        // A one-word scene ("Начало") says nothing to draw; the headline of its slide does.
        let described = addSlideText ? Self.describe(text, slideLines: lines) : text
        let translatedText = await english(described)
        var translatedTitle = title
        if let title { translatedTitle = await english(title) ?? title }
        // A slide as a whole makes Image Playground fail; its picture part (the fox, not the text) works.
        var source = reference
        if isSlide {
            source = image.flatMap { illustration(in: $0, avoiding: found.map(\.box)) }.flatMap(saveTemporary)
        }
        return PlaygroundInput(text: translatedText ?? described, title: translatedTitle,
                               reference: source, untranslated: translatedText == nil)
    }

    /// Short scene text gets the first lines of the picture's own text (its headline) added.
    static func describe(_ text: String, slideLines: [String]) -> String {
        let words = text.split(whereSeparator: \.isWhitespace).count
        guard words < 6, !slideLines.isEmpty else { return text }
        var headline = ""
        for line in slideLines where headline.count < 160 {
            headline += (headline.isEmpty ? "" : " ") + line
        }
        return text.isEmpty ? headline : "\(text). \(headline)"
    }

    /// The text itself when Image Playground reads it, an English translation when the languages are
    /// installed for Apple Translate, nil when neither works.
    static func english(_ text: String) async -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let language = recognizer.dominantLanguage else { return text }
        if understood.contains(language.rawValue) { return text }
        guard #available(macOS 26.0, *) else { return nil }
        let session = TranslationSession(installedSource: Locale.Language(identifier: language.rawValue),
                                         target: Locale.Language(identifier: "en"))
        guard await session.isReady else { return nil }
        return try? await session.translate(text).targetText
    }

    struct TextLine {
        var string: String
        /// Normalized, origin at the bottom left (Vision).
        var box: CGRect
    }

    static func loadImage(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// Lines of text Vision reads in the picture, top to bottom. Several of them mean a slide or a page.
    static func recognizeText(_ image: CGImage) -> [TextLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ru-RU", "en-US"]
        request.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? [])
            .sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
            .compactMap { observation in
                observation.topCandidates(1).first.map { TextLine(string: $0.string, box: observation.boundingBox) }
            }
            .filter { $0.string.count > 2 }
    }

    /// The biggest object Vision notices that is mostly free of text, cropped out of the picture.
    static func illustration(in image: CGImage, avoiding text: [CGRect]) -> CGImage? {
        let request = VNGenerateObjectnessBasedSaliencyImageRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        let objects = request.results?.first?.salientObjects?.map(\.boundingBox) ?? []
        let candidates = objects.filter { box in
            let covered = text.reduce(0.0) { sum, line in
                let overlap = box.intersection(line)
                return overlap.isNull ? sum : sum + overlap.width * overlap.height
            }
            return box.width * box.height > 0.04 && covered < box.width * box.height * 0.15
        }
        guard let best = candidates.max(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let rect = CGRect(x: best.minX * size.width, y: (1 - best.maxY) * size.height,
                          width: best.width * size.width, height: best.height * size.height)
            .insetBy(dx: -size.width * 0.02, dy: -size.height * 0.02)
            .intersection(CGRect(origin: .zero, size: size))
        return image.cropping(to: rect.integral)
    }

    static func saveTemporary(_ image: CGImage) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("playground-\(UUID().uuidString).png")
        return (try? PNGFile.write(image, to: url)) == nil ? nil : url
    }

    public static let translationHelp = """
        Image Playground doesn't read this language. Add English and your language in System Settings → General → \
        Language & Region → Translation Languages, and the app translates the scene text for it. Or write the scene in English.
        """

    /// Apple's error, in words that say what to do.
    public static func explain(_ error: Error) -> String? {
        guard let error = error as? ImageCreator.Error else { return nil }
        switch error {
        case .unsupportedLanguage:
            return translationHelp
        case .unsupportedInputImage:
            return "Image Playground can't build on this picture. Draw from the text only."
        case .conceptsRequirePersonIdentity, .faceInImageTooSmall:
            return "Image Playground needs a clear photo of the person for this. Describe the scene without a real person."
        case .notSupported, .unavailable:
            // The app opens the Image Playground window instead, which works where drawing in the background doesn't.
            return nil
        case .backgroundCreationForbidden:
            return "Image Playground draws only while Story Studio is in front. Keep the window open and try again."
        case .creationCancelled:
            return nil
        default:
            return "Image Playground couldn't draw this scene. Try simpler words: who is in the picture, where, and what they do."
        }
    }
}
