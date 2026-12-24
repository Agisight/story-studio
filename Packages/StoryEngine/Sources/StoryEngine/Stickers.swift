import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreText
import Foundation

/// One point of an emoji's animation: where it is, how big, how turned and how visible
/// at a moment of its scene.
public struct StickerKey: Equatable, Sendable {
    /// When, as a fraction of the scene (0 = scene start, 1 = scene end), so the animation
    /// stretches with the scene when the text, a clip or the narration changes its length.
    public var time: Double
    /// Centre of the emoji in the output frame, 0…1, origin bottom-left (like the rest of the engine).
    public var position: CGPoint
    /// Height of the emoji as a fraction of the frame's shorter side, so it looks the same in 16:9 and 9:16.
    public var size: Double
    /// Degrees, clockwise.
    public var rotation: Double
    /// 0…1
    public var opacity: Double

    public init(time: Double = 0, position: CGPoint = CGPoint(x: 0.5, y: 0.5), size: Double = 0.25,
                rotation: Double = 0, opacity: Double = 1) {
        self.time = time
        self.position = position
        self.size = size
        self.rotation = rotation
        self.opacity = opacity
    }
}

/// How an emoji travels between its points.
public enum StickerCurve: String, Codable, CaseIterable, Identifiable, Sendable {
    /// A smooth path through every point, without stopping (Catmull-Rom).
    case smooth
    /// Slows down and stops at every point.
    case easeInOut = "ease"
    /// Straight lines at constant speed.
    case linear

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smooth: "Smooth path"
        case .easeInOut: "Stop at points"
        case .linear: "Linear"
        }
    }
}

/// An emoji over a scene, animated by its points (keyframes). Before the first point and after
/// the last one it holds still.
public struct SceneSticker: Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// One emoji (one grapheme, e.g. "🦊" or "👩🏽‍🚀").
    public var emoji: String
    /// Sorted by time; never empty.
    public private(set) var keys: [StickerKey]
    public var curve: StickerCurve = .smooth

    public init(emoji: String, keys: [StickerKey] = [StickerKey()], curve: StickerCurve = .smooth) {
        self.emoji = emoji
        self.keys = keys.isEmpty ? [StickerKey()] : keys.sorted { $0.time < $1.time }
        self.curve = curve
    }

    /// The emoji's state at `progress` (0…1 of the scene).
    public func value(at progress: Double) -> StickerKey {
        let t = min(max(progress, 0), 1)
        let first = keys[0], last = keys[keys.count - 1]
        guard keys.count > 1, t > first.time else { return with(first, time: t) }
        guard t < last.time else { return with(last, time: t) }

        let i = keys.lastIndex { $0.time <= t } ?? 0
        let a = keys[i], b = keys[i + 1]
        let span = b.time - a.time
        let u = span > 0 ? (t - a.time) / span : 1
        var result: StickerKey
        switch curve {
        case .linear:
            result = Self.mix(a, b, u)
        case .easeInOut:
            result = Self.mix(a, b, Easing.smooth(u))
        case .smooth:
            let before = keys[max(i - 1, 0)], after = keys[min(i + 2, keys.count - 1)]
            func spline(_ value: (StickerKey) -> Double) -> Double {
                Self.catmullRom(value(before), value(a), value(b), value(after), u)
            }
            result = StickerKey(position: CGPoint(x: spline { Double($0.position.x) }, y: spline { Double($0.position.y) }),
                                size: spline(\.size), rotation: spline(\.rotation), opacity: spline(\.opacity))
        }
        result.time = t
        // A smooth path can overshoot a little between points.
        result.size = max(result.size, 0)
        result.opacity = min(max(result.opacity, 0), 1)
        return result
    }

    /// The index of the point at `time`, made from the current animated value when there is none yet
    /// (within `tolerance`). Editing at the playhead always edits or adds a point there.
    @discardableResult
    public mutating func keyIndex(at time: Double, tolerance: Double) -> Int {
        let t = min(max(time, 0), 1)
        if let index = keys.firstIndex(where: { abs($0.time - t) <= tolerance }) { return index }
        keys.append(value(at: t))
        keys.sort { $0.time < $1.time }
        return keys.firstIndex { $0.time == t } ?? 0
    }

    public mutating func setKey(_ key: StickerKey, at index: Int) {
        guard keys.indices.contains(index) else { return }
        var key = key
        key.time = min(max(key.time, 0), 1)
        key.size = min(max(key.size, 0), 3)
        key.opacity = min(max(key.opacity, 0), 1)
        keys[index] = key
        keys.sort { $0.time < $1.time }
    }

    /// The last point can't be removed.
    public mutating func removeKey(at index: Int) {
        guard keys.count > 1, keys.indices.contains(index) else { return }
        keys.remove(at: index)
    }

    public mutating func setKeys(_ keys: [StickerKey]) {
        guard !keys.isEmpty else { return }
        self.keys = keys.sorted { $0.time < $1.time }
    }

    /// The point a ready-made motion starts from: the first one or, when the emoji isn't in the picture yet
    /// at its first point (it pops in, fades in or flies in), its visible point nearest to the middle of the scene.
    public var resting: StickerKey {
        func isShown(_ key: StickerKey) -> Bool {
            key.size > 0.001 && key.opacity > 0.001
                && (0...1).contains(key.position.x) && (0...1).contains(key.position.y)
        }
        if isShown(keys[0]) { return keys[0] }
        return keys.filter(isShown).min { abs($0.time - 0.5) < abs($1.time - 0.5) } ?? keys[0]
    }

    /// The emoji at `progress`, or as it rests while it is barely there (popping in, faded, off screen):
    /// "twice as big" and "move it here" are about the emoji the user has in mind.
    public func settledValue(at progress: Double) -> StickerKey {
        let now = value(at: progress), resting = resting
        let isSettled = now.size >= resting.size / 2 && now.opacity >= resting.opacity / 2
            && (0...1).contains(now.position.x) && (0...1).contains(now.position.y)
        return isSettled ? now : resting
    }

    private func with(_ key: StickerKey, time: Double) -> StickerKey {
        var key = key
        key.time = time
        return key
    }

    private static func mix(_ a: StickerKey, _ b: StickerKey, _ u: Double) -> StickerKey {
        func lerp(_ x: Double, _ y: Double) -> Double { x + (y - x) * u }
        return StickerKey(position: CGPoint(x: lerp(a.position.x, b.position.x), y: lerp(a.position.y, b.position.y)),
                          size: lerp(a.size, b.size), rotation: lerp(a.rotation, b.rotation),
                          opacity: lerp(a.opacity, b.opacity))
    }

    private static func catmullRom(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ u: Double) -> Double {
        let u2 = u * u, u3 = u2 * u
        return 0.5 * (2 * p1 + (p2 - p0) * u + (2 * p0 - 5 * p1 + 4 * p2 - p3) * u2 + (3 * p1 - p0 - 3 * p2 + p3) * u3)
    }
}

/// Ready-made animations. They start from where the emoji rests (its first visible point) and replace its points.
public enum StickerPreset: String, CaseIterable, Identifiable, Sendable {
    case still, popIn, bounce, floatAcross, spin, fadeInOut

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .still: "Still"
        case .popIn: "Pop in"
        case .bounce: "Bounce"
        case .floatAcross: "Float across"
        case .spin: "Spin"
        case .fadeInOut: "Fade in and out"
        }
    }

    public func apply(to sticker: inout SceneSticker) {
        let base = sticker.resting
        let p = base.position, s = base.size
        func key(_ t: Double, x: Double? = nil, y: Double? = nil, size: Double? = nil,
                 rotation: Double = 0, opacity: Double = 1) -> StickerKey {
            StickerKey(time: t, position: CGPoint(x: x ?? p.x, y: y ?? p.y), size: size ?? s,
                       rotation: base.rotation + rotation, opacity: opacity)
        }
        switch self {
        case .still:
            sticker.setKeys([key(0)])
        case .popIn:
            sticker.setKeys([key(0, size: 0, opacity: 0), key(0.1, size: s * 1.25), key(0.18, size: s)])
            sticker.curve = .easeInOut
        case .bounce:
            let height = s * 0.4
            sticker.setKeys((0...8).map { step in
                key(Double(step) / 8, y: step.isMultiple(of: 2) ? p.y : p.y + height)
            })
            sticker.curve = .easeInOut
        case .floatAcross:
            let half = s / 2 + 0.05
            sticker.setKeys((0...4).map { step in
                let t = Double(step) / 4
                return key(t, x: -half + (1 + 2 * half) * t, y: p.y + (step.isMultiple(of: 2) ? 0 : 0.04))
            })
            sticker.curve = .smooth
        case .spin:
            sticker.setKeys([key(0), key(1, rotation: 360)])
            sticker.curve = .linear
        case .fadeInOut:
            sticker.setKeys([key(0, opacity: 0), key(0.15), key(0.85), key(1, opacity: 0)])
            sticker.curve = .easeInOut
        }
    }
}

/// A short list of emoji to drop on a scene in one click. Every other emoji comes from the
/// system Character Viewer (Apple Color Emoji, the same font as everywhere on the Mac).
public enum EmojiPalette {
    public static let groups: [(name: String, emoji: [String])] = [
        ("Faces", ["😀", "😂", "🥰", "😍", "😎", "🤩", "😮", "😱", "😢", "😡", "🤔", "😴", "🥳", "🤗", "😇", "🙈"]),
        ("Hands & hearts", ["👍", "👏", "🙌", "👋", "🤞", "✌️", "💪", "🙏", "❤️", "🧡", "💛", "💚", "💙", "💜", "💔", "💖"]),
        ("Animals", ["🐶", "🐱", "🦊", "🐻", "🐼", "🐰", "🦁", "🐸", "🐧", "🦉", "🦋", "🐝", "🐟", "🐬", "🦄", "🐉"]),
        ("Nature & weather", ["☀️", "🌙", "⭐️", "🌟", "✨", "☁️", "🌧️", "⛈️", "❄️", "🌈", "🔥", "💧", "🌸", "🌻", "🍀", "🍂"]),
        ("Things", ["🎈", "🎁", "🎉", "🎵", "📚", "✏️", "💡", "🔑", "⏰", "📷", "🚀", "✈️", "🚗", "🏠", "🏰", "⚽️"]),
        ("Signs", ["❗️", "❓", "💬", "💭", "💤", "💥", "💫", "💯", "✅", "❌", "➡️", "⬅️", "⬆️", "⬇️", "🔴", "🟢"]),
    ]
}

/// Draws emoji with Core Text (Apple Color Emoji) and places them over a scene frame.
enum StickerRenderer {
    /// Emoji are drawn once at this font size and scaled down per frame.
    static let fontSize: CGFloat = 400
    /// Side of the square bitmap an emoji is drawn into.
    static let side = Int(fontSize * 1.25)

    private final class Cache: @unchecked Sendable {
        private let lock = NSLock()
        private var images: [String: CIImage] = [:]

        func image(for emoji: String, make: () -> CIImage?) -> CIImage? {
            lock.lock()
            defer { lock.unlock() }
            if let cached = images[emoji] { return cached }
            let image = make()
            images[emoji] = image
            return image
        }
    }

    private static let cache = Cache()

    /// A square image, `side` × `side`, with the emoji in the middle; nil for empty text.
    static func image(for emoji: String) -> CIImage? {
        guard !emoji.isEmpty else { return nil }
        return cache.image(for: emoji) { draw(emoji) }
    }

    private static func draw(_ emoji: String) -> CIImage? {
        // Characters the emoji font lacks fall back to the system font inside Core Text.
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        guard width > 0,
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let box = CGFloat(side)
        // Wider text (a few characters) is shrunk to fit the square.
        let fit = min(1, box * 0.96 / width, box * 0.96 / (ascent + descent))
        context.translateBy(x: box / 2, y: box / 2)
        context.scaleBy(x: fit, y: fit)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: -width / 2, y: (descent - ascent) / 2)
        CTLineDraw(line, context)
        return context.makeImage().map { CIImage(cgImage: $0) }
    }

    /// Puts the scene's emoji over its frame at `progress` (0…1 of the scene).
    static func compose(_ stickers: [SceneSticker], over frame: CIImage, canvas: CGRect, progress: Double) -> CIImage {
        guard !stickers.isEmpty else { return frame }
        var result = frame
        let unit = min(canvas.width, canvas.height)
        for sticker in stickers {
            let value = sticker.value(at: progress)
            guard value.opacity > 0.001, value.size > 0.001, let art = image(for: sticker.emoji) else { continue }
            let half = art.extent.width / 2
            let scale = CGFloat(value.size) * unit / art.extent.height
            let transform = CGAffineTransform(translationX: -half, y: -half)
                .concatenating(CGAffineTransform(scaleX: scale, y: scale))
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(-value.rotation * .pi / 180)))
                .concatenating(CGAffineTransform(translationX: value.position.x * canvas.width,
                                                 y: value.position.y * canvas.height))
            var layer = art.transformed(by: transform)
            if value.opacity < 1 {
                let filter = CIFilter.colorMatrix()
                filter.inputImage = layer
                filter.aVector = CIVector(x: 0, y: 0, z: 0, w: CGFloat(value.opacity))
                layer = filter.outputImage ?? layer
            }
            result = layer.composited(over: result)
        }
        // Emoji partly off screen must not show in the neighbour scene during a push.
        return result.cropped(to: canvas)
    }
}
