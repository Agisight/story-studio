import CoreGraphics

/// Ken Burns move: a crop rectangle in image pixels (origin bottom-left) animated from `start` to `end`.
public struct CameraPath: Equatable, Sendable {
    public var start: CGRect
    public var end: CGRect

    public func rect(at progress: Double) -> CGRect {
        let p = CGFloat(Easing.smooth(progress))
        return CGRect(x: start.minX + (end.minX - start.minX) * p,
                      y: start.minY + (end.minY - start.minY) * p,
                      width: start.width + (end.width - start.width) * p,
                      height: start.height + (end.height - start.height) * p)
    }
}

public enum CameraPlanner {
    /// Zoom limits relative to the widest crop. Above ~1.45 small images get visibly soft.
    static let minZoom: CGFloat = 1.12
    static let maxZoom: CGFloat = 1.45
    /// Zoom when Vision found no subject: a gentle push to the centre.
    static let fallbackZoom: CGFloat = 1.15
    /// Room around the subject in the close-up.
    static let subjectPadding: CGFloat = 1.5

    public static func path(imageSize: CGSize, aspect: CGFloat, focus: CGRect?, move: CameraMove) -> CameraPath {
        let base = coverSize(imageSize: imageSize, aspect: aspect)
        var center = CGPoint(x: imageSize.width / 2, y: imageSize.height / 2)
        var zoom = fallbackZoom

        if let focus {
            let box = CGRect(x: focus.minX * imageSize.width, y: focus.minY * imageSize.height,
                             width: focus.width * imageSize.width, height: focus.height * imageSize.height)
            center = CGPoint(x: box.midX, y: box.midY)
            let fit = min(base.width / max(box.width * subjectPadding, 1),
                          base.height / max(box.height * subjectPadding, 1))
            zoom = min(max(fit, minZoom), maxZoom)
        }

        // Both ends are centred on the subject, so it stays in frame in 9:16 as well.
        let wide = crop(imageSize: imageSize, base: base, center: center, zoom: 1)
        let close = crop(imageSize: imageSize, base: base, center: center, zoom: zoom)
        switch move {
        case .pushIn: return CameraPath(start: wide, end: close)
        case .pullOut: return CameraPath(start: close, end: wide)
        }
    }

    /// Same move in image-relative units (0...1, origin bottom-left), so it applies to the picture
    /// and to a clip generated from it. A hand-picked framing wins over the automatic one.
    public static func normalizedPath(imageSize: CGSize, aspect: CGFloat, focus: CGRect?, move: CameraMove,
                                      framing: CameraFraming? = nil) -> CameraPath {
        if let framing { return CameraPath(start: framing.start, end: framing.end) }
        let pixels = path(imageSize: imageSize, aspect: aspect, focus: focus, move: move)
        return CameraPath(start: normalize(pixels.start, in: imageSize), end: normalize(pixels.end, in: imageSize))
    }

    /// Default framing for the editor: the automatic push-in or pull-out, ready to adjust.
    public static func automaticFraming(imageSize: CGSize, format: OutputFormat, focus: CGRect?,
                                        move: CameraMove) -> CameraFraming {
        let path = normalizedPath(imageSize: imageSize, aspect: format.aspect, focus: focus, move: move)
        return CameraFraming(start: path.start, end: path.end)
    }

    /// Keeps a normalized crop inside the image with the output aspect ratio, after the user dragged it.
    /// `widthFraction` is the crop width relative to the image width.
    public static func fittedRect(center: CGPoint, widthFraction: CGFloat, imageSize: CGSize, aspect: CGFloat) -> CGRect {
        let base = coverSize(imageSize: imageSize, aspect: aspect)
        let maxWidth = base.width / imageSize.width
        let width = min(max(widthFraction, maxWidth / 4), maxWidth)
        // Height in image-relative units that keeps the pixel aspect equal to `aspect`.
        let height = width * imageSize.width / aspect / imageSize.height
        let x = min(max(center.x - width / 2, 0), 1 - width)
        let y = min(max(center.y - height / 2, 0), 1 - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func normalize(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
               width: rect.width / size.width, height: rect.height / size.height)
    }

    /// Largest rectangle with the output aspect ratio that fits inside the image.
    static func coverSize(imageSize: CGSize, aspect: CGFloat) -> CGSize {
        if imageSize.width / imageSize.height > aspect {
            return CGSize(width: imageSize.height * aspect, height: imageSize.height)
        }
        return CGSize(width: imageSize.width, height: imageSize.width / aspect)
    }

    static func crop(imageSize: CGSize, base: CGSize, center: CGPoint, zoom: CGFloat) -> CGRect {
        let width = base.width / zoom
        let height = base.height / zoom
        let x = min(max(center.x - width / 2, 0), imageSize.width - width)
        let y = min(max(center.y - height / 2, 0), imageSize.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}

enum Easing {
    /// Smoothstep: slow start, slow end.
    static func smooth(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        return x * x * (3 - 2 * x)
    }
}
