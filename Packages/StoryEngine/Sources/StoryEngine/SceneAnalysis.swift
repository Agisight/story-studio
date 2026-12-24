import CoreGraphics
import Foundation
import ImageIO
import Vision

/// A scene image decoded once and analysed with Vision, ready for rendering.
public struct PreparedScene: @unchecked Sendable {
    /// Upright image, longest side capped (4096 px by default).
    public let image: CGImage
    public let thumbnail: CGImage
    /// Main subject from Vision saliency, normalized, origin at bottom-left. `nil` if nothing stood out.
    public let focus: CGRect?
    /// The scene's generated clip, opened. Used only while it matches `StoryScene.activeClip`.
    public var clip: PreparedClip?
    /// Cut-out subject, only for scenes with "living picture" on.
    public var subject: SubjectLayer?

    public var pixelSize: CGSize { CGSize(width: image.width, height: image.height) }

    public init(image: CGImage, thumbnail: CGImage, focus: CGRect?, clip: PreparedClip? = nil,
                subject: SubjectLayer? = nil) {
        self.image = image
        self.thumbnail = thumbnail
        self.focus = focus
        self.clip = clip
        self.subject = subject
    }
}

enum ImageLoader {
    /// Decodes an image with EXIF orientation applied and the longest side limited to `maxPixelSize`.
    static func load(_ url: URL, maxPixelSize: Int) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw StoryError.unreadableImage(url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw StoryError.unreadableImage(url)
        }
        return image
    }
}

public enum SaliencyAnalyzer {
    /// Where people will look first: the most confident attention-based salient object.
    /// Returns a normalized rect with origin at bottom-left (Vision and Core Image convention).
    public static func focusRect(in image: CGImage) -> CGRect? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let objects = request.results?.first?.salientObjects, !objects.isEmpty else { return nil }
        let best = objects.max { lhs, rhs in
            if lhs.confidence != rhs.confidence { return lhs.confidence < rhs.confidence }
            return lhs.boundingBox.width * lhs.boundingBox.height < rhs.boundingBox.width * rhs.boundingBox.height
        }
        return best?.boundingBox
    }
}
