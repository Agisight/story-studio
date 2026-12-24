import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One part of a picture, such as a cloak or a bag: how much every pixel belongs to it, 0…255.
/// It covers the whole picture at a small size, rows from the top.
public struct PartMask: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let alpha: [UInt8]

    public init(width: Int, height: Int, alpha: [UInt8]) {
        self.width = width
        self.height = height
        self.alpha = alpha
    }

    /// The part's bounds, 0…1 of the picture with the origin at the bottom-left; nil when it is empty.
    public var bounds: CGRect? {
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            for column in 0..<width where alpha[row * width + column] > 127 {
                minX = min(minX, column); maxX = max(maxX, column)
                minY = min(minY, row); maxY = max(maxY, row)
            }
        }
        guard maxX >= minX else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x: CGFloat(minX) / w, y: 1 - CGFloat(maxY + 1) / h,
                      width: CGFloat(maxX - minX + 1) / w, height: CGFloat(maxY - minY + 1) / h)
    }

    /// Share of the picture the part takes, 0…1.
    public var coverage: Double {
        guard !alpha.isEmpty else { return 0 }
        return Double(alpha.lazy.filter { $0 > 127 }.count) / Double(alpha.count)
    }

    /// Whether the point (0…1, origin bottom-left) is inside the part.
    public func contains(_ point: CGPoint) -> Bool {
        guard width > 0, height > 0 else { return false }
        let x = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let y = min(max(Int((1 - point.y) * CGFloat(height)), 0), height - 1)
        return alpha[y * width + x] > 127
    }

    /// Both parts together.
    public func union(_ other: PartMask) -> PartMask {
        guard other.width == width, other.height == height else { return self }
        return PartMask(width: width, height: height, alpha: zip(alpha, other.alpha).map { max($0, $1) })
    }

    /// The part for showing on the preview: lightly tinted inside, with a bright outline.
    public func overlay(red: UInt8 = 255, green: UInt8 = 214, blue: UInt8 = 10) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        func inside(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < width && y < height && alpha[y * width + x] > 127
        }
        for y in 0..<height {
            for x in 0..<width where inside(x, y) {
                let edge = !inside(x - 1, y) || !inside(x + 1, y) || !inside(x, y - 1) || !inside(x, y + 1)
                let opacity: Double = edge ? 1 : 0.28
                // Premultiplied.
                let index = (y * width + x) * 4
                pixels[index] = UInt8(Double(red) * opacity)
                pixels[index + 1] = UInt8(Double(green) * opacity)
                pixels[index + 2] = UInt8(Double(blue) * opacity)
                pixels[index + 3] = UInt8(255 * opacity)
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

// MARK: - Finding a part

/// Finds the part of a picture under a click by its colour, on this Mac and without a model: from the
/// clicked pixel it spreads to neighbours of a similar colour, and stops at sharp changes of colour.
/// Folds and shadows change mostly the lightness, so lightness counts less than colour.
public enum PartFinder {
    /// Longest side of the grid the part is looked for on.
    static let gridSize = 480

    /// How far a pixel's colour may be from the clicked one (Lab, lightness weighted down).
    static let colourReach: Float = 22
    /// How much change of colour a path from the click may collect. Squared steps, so a few sharp edges cost
    /// far more than many soft ones.
    static let pathReach: Float = 60
    static let lightnessWeight: Float = 0.4

    /// The part at `point` (0…1, origin bottom-left). `objects` keeps it inside the object that was clicked,
    /// so a green cloak doesn't spill into a green forest behind it.
    static func part(at point: CGPoint, in image: CGImage, objects: ObjectMap?) -> PartMask? {
        guard let grid = LabGrid(image, longestSide: gridSize) else { return nil }
        let width = grid.width, height = grid.height
        let x = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let y = min(max(Int((1 - point.y) * CGFloat(height)), 0), height - 1)

        // Which object every grid pixel belongs to; the part stays in the clicked one.
        var allowed: [Bool]?
        if let objects, objects.width > 0, objects.height > 0 {
            let label = objects.label(at: point) ?? 0
            allowed = (0..<(width * height)).map { index in
                let column = (index % width) * objects.width / width
                let row = (index / width) * objects.height / height
                return objects.pixels[row * objects.width + column] == label
            }
        }

        var colour = [SIMD3<Float>](repeating: .zero, count: width * height)
        for index in colour.indices {
            colour[index] = SIMD3(grid.lab[index * 3] * lightnessWeight, grid.lab[index * 3 + 1], grid.lab[index * 3 + 2])
        }
        let seed = medianColour(colour, width: width, height: height, x: x, y: y)

        var cost = [Float](repeating: .infinity, count: width * height)
        var heap = MinHeap()
        let start = y * width + x
        cost[start] = 0
        heap.push(0, start)
        while let (reached, index) = heap.pop() {
            guard reached <= cost[index] else { continue }
            let px = index % width, py = index / width
            let here = colour[index]
            for (nx, ny) in [(px + 1, py), (px - 1, py), (px, py + 1), (px, py - 1)]
            where nx >= 0 && ny >= 0 && nx < width && ny < height {
                let next = ny * width + nx
                if let allowed, !allowed[next] { continue }
                let there = colour[next]
                guard length(there - seed) <= colourReach else { continue }
                let step = length(there - here)
                let total = reached + step * step / 4 + 0.02
                if total < cost[next], total < pathReach {
                    cost[next] = total
                    heap.push(total, next)
                }
            }
        }
        var inside = cost.map { $0 < pathReach }
        fillSmallHoles(&inside, width: width, height: height)
        let alpha = inside.map { $0 ? UInt8(255) : 0 }
        return PartMask(width: width, height: height, alpha: alpha)
    }

    /// The whole object under `point`, as a part.
    static func object(at point: CGPoint, objects: ObjectMap) -> PartMask? {
        guard let label = objects.label(near: point), label != 0 else { return nil }
        return PartMask(width: objects.width, height: objects.height,
                        alpha: objects.pixels.map { $0 == label ? 255 : 0 })
    }

    private static func length(_ vector: SIMD3<Float>) -> Float { (vector * vector).sum().squareRoot() }

    /// The clicked colour, from a few pixels around the click, so one odd pixel doesn't decide.
    private static func medianColour(_ colour: [SIMD3<Float>], width: Int, height: Int, x: Int, y: Int) -> SIMD3<Float> {
        var samples: [SIMD3<Float>] = []
        for row in max(y - 2, 0)...min(y + 2, height - 1) {
            for column in max(x - 2, 0)...min(x + 2, width - 1) { samples.append(colour[row * width + column]) }
        }
        func median(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
        return SIMD3(median(samples.map(\.x)), median(samples.map(\.y)), median(samples.map(\.z)))
    }

    /// Small holes inside a part are highlights, stitches or a brooch: they belong to it. A hole is small
    /// when it is less than a fifth of the part and doesn't touch the picture's edge.
    static func fillSmallHoles(_ inside: inout [Bool], width: Int, height: Int) {
        let partSize = inside.lazy.filter { $0 }.count
        var seen = inside
        for start in seen.indices where !seen[start] {
            var stack = [start], hole: [Int] = [], touchesEdge = false
            seen[start] = true
            while let index = stack.popLast() {
                hole.append(index)
                let x = index % width, y = index / width
                if x == 0 || y == 0 || x == width - 1 || y == height - 1 { touchesEdge = true }
                for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
                where nx >= 0 && ny >= 0 && nx < width && ny < height && !seen[ny * width + nx] {
                    seen[ny * width + nx] = true
                    stack.append(ny * width + nx)
                }
            }
            if !touchesEdge, hole.count * 5 < partSize { for index in hole { inside[index] = true } }
        }
    }
}

/// A binary heap of (cost, pixel), cheapest first.
private struct MinHeap {
    private var items: [(Float, Int)] = []

    mutating func push(_ cost: Float, _ index: Int) {
        items.append((cost, index))
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard items[child].0 < items[parent].0 else { break }
            items.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> (Float, Int)? {
        guard !items.isEmpty else { return nil }
        let top = items[0]
        let last = items.removeLast()
        guard !items.isEmpty else { return top }
        items[0] = last
        var parent = 0
        while true {
            let left = parent * 2 + 1, right = left + 1
            var smallest = parent
            if left < items.count, items[left].0 < items[smallest].0 { smallest = left }
            if right < items.count, items[right].0 < items[smallest].0 { smallest = right }
            guard smallest != parent else { break }
            items.swapAt(parent, smallest)
            parent = smallest
        }
        return top
    }
}

// MARK: - Colour

/// A picture as sRGB bytes, rows from the top.
struct RGBAImage {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    /// `image` drawn at `width`×`height` (its own size when nil).
    init?(_ image: CGImage, width: Int? = nil, height: Int? = nil) {
        let width = width ?? image.width, height = height ?? image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }

    var cgImage: CGImage? {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// A picture in CIE Lab, on a small grid, with a light blur so cloth texture doesn't read as edges.
struct LabGrid {
    let width: Int
    let height: Int
    /// L, a, b for every pixel.
    let lab: [Float]

    init?(_ image: CGImage, longestSide: Int) {
        let scale = min(1, Double(longestSide) / Double(max(image.width, image.height)))
        let width = max(Int(Double(image.width) * scale), 1), height = max(Int(Double(image.height) * scale), 1)
        guard let rgba = RGBAImage(image, width: width, height: height) else { return nil }
        var lab = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            let value = Lab(red: rgba.pixels[index * 4], green: rgba.pixels[index * 4 + 1], blue: rgba.pixels[index * 4 + 2])
            lab[index * 3] = value.l
            lab[index * 3 + 1] = value.a
            lab[index * 3 + 2] = value.b
        }
        // 3×3 box blur.
        var blurred = lab
        for y in 0..<height {
            for x in 0..<width {
                var sum = SIMD3<Float>.zero, count: Float = 0
                for row in max(y - 1, 0)...min(y + 1, height - 1) {
                    for column in max(x - 1, 0)...min(x + 1, width - 1) {
                        let index = (row * width + column) * 3
                        sum += SIMD3(lab[index], lab[index + 1], lab[index + 2])
                        count += 1
                    }
                }
                let index = (y * width + x) * 3
                blurred[index] = sum.x / count
                blurred[index + 1] = sum.y / count
                blurred[index + 2] = sum.z / count
            }
        }
        self.width = width
        self.height = height
        self.lab = blurred
    }
}

/// CIE Lab with the D65 white point, from and to sRGB bytes.
struct Lab: Equatable {
    var l: Float
    var a: Float
    var b: Float

    init(l: Float, a: Float, b: Float) {
        self.l = l
        self.a = a
        self.b = b
    }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        let r = Self.linear[Int(red)], g = Self.linear[Int(green)], bl = Self.linear[Int(blue)]
        let x = (0.4124 * r + 0.3576 * g + 0.1805 * bl) / 0.95047
        let y = 0.2126 * r + 0.7152 * g + 0.0722 * bl
        let z = (0.0193 * r + 0.1192 * g + 0.9505 * bl) / 1.08883
        let fx = Self.f(x), fy = Self.f(y), fz = Self.f(z)
        self.init(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    var chroma: Float { (a * a + b * b).squareRoot() }

    var rgb: (UInt8, UInt8, UInt8) {
        let fy = (l + 16) / 116, fx = fy + a / 500, fz = fy - b / 200
        func inverse(_ t: Float) -> Float { t * t * t > 0.008856 ? t * t * t : (t - 16 / 116) / 7.787 }
        let x = inverse(fx) * 0.95047, y = inverse(fy), z = inverse(fz) * 1.08883
        let r = 3.2406 * x - 1.5372 * y - 0.4986 * z
        let g = -0.9689 * x + 1.8758 * y + 0.0415 * z
        let bl = 0.0557 * x - 0.2040 * y + 1.0570 * z
        func byte(_ c: Float) -> UInt8 {
            let c = min(max(c, 0), 1)
            let s = c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055
            return UInt8((s * 255).rounded())
        }
        return (byte(r), byte(g), byte(bl))
    }

    private static func f(_ t: Float) -> Float { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }

    private static let linear: [Float] = (0...255).map { value in
        let c = Float(value) / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
}

/// A colour named by the user or the agent: "red", "#c0392b", "красный".
public struct PaintColor: Equatable, Sendable {
    public var name: String
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(name: String, red: UInt8, green: UInt8, blue: UInt8) {
        self.name = name
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Reads a hex code, an English colour name, or a Russian one in any form ("красным", "в синий").
    public init?(spoken text: String) {
        let word = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if let hex = Self.hex(word) {
            self = hex
            return
        }
        let simple = word.filter { $0.isLetter || $0 == " " }
        if let named = Self.named.first(where: { $0.name == simple || $0.name.replacingOccurrences(of: " ", with: "") == simple }) {
            self = named
            return
        }
        // Russian words change their endings: "красный", "красным", "красную".
        for token in simple.split(separator: " ").reversed() {
            if let (_, english) = Self.russian.first(where: {
                   token.hasPrefix($0.stem) && Self.endings.contains(String(token.dropFirst($0.stem.count)))
               }),
               let named = Self.named.first(where: { $0.name == english }) {
                self = named
                return
            }
            if let named = Self.named.first(where: { $0.name == token }) {
                self = named
                return
            }
        }
        return nil
    }

    var lab: Lab { Lab(red: red, green: green, blue: blue) }

    private static func hex(_ text: String) -> PaintColor? {
        var digits = text
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else { return nil }
        return PaintColor(name: "#" + digits, red: UInt8(value >> 16 & 0xFF), green: UInt8(value >> 8 & 0xFF),
                          blue: UInt8(value & 0xFF))
    }

    /// Rich, slightly muted colours: they look painted rather than neon.
    static let named: [PaintColor] = [
        .init(name: "red", red: 196, green: 30, blue: 42),
        .init(name: "dark red", red: 128, green: 20, blue: 30),
        .init(name: "orange", red: 230, green: 120, blue: 30),
        .init(name: "yellow", red: 240, green: 200, blue: 50),
        .init(name: "gold", red: 212, green: 160, blue: 40),
        .init(name: "green", red: 50, green: 140, blue: 60),
        .init(name: "dark green", red: 30, green: 80, blue: 40),
        .init(name: "light green", red: 140, green: 200, blue: 100),
        .init(name: "teal", red: 30, green: 120, blue: 120),
        .init(name: "blue", red: 40, green: 80, blue: 190),
        .init(name: "light blue", red: 110, green: 170, blue: 230),
        .init(name: "navy", red: 25, green: 35, blue: 90),
        .init(name: "purple", red: 120, green: 50, blue: 160),
        .init(name: "violet", red: 140, green: 90, blue: 200),
        .init(name: "pink", red: 235, green: 120, blue: 170),
        .init(name: "brown", red: 120, green: 75, blue: 40),
        .init(name: "beige", red: 215, green: 195, blue: 160),
        .init(name: "white", red: 240, green: 238, blue: 232),
        .init(name: "gray", red: 128, green: 128, blue: 128),
        .init(name: "grey", red: 128, green: 128, blue: 128),
        .init(name: "black", red: 28, green: 28, blue: 30),
    ]

    /// Russian adjective stems, the longer first so "тёмно-красн" wins over "красн".
    private static let russian: [(stem: String, english: String)] = [
        ("тёмнокрасн", "dark red"), ("темнокрасн", "dark red"), ("бордов", "dark red"), ("красн", "red"),
        ("оранжев", "orange"), ("рыж", "orange"), ("жёлт", "yellow"), ("желт", "yellow"), ("золот", "gold"),
        ("тёмнозелён", "dark green"), ("темнозелен", "dark green"), ("салатов", "light green"), ("зелён", "green"),
        ("зелен", "green"), ("бирюзов", "teal"), ("голуб", "light blue"), ("тёмносин", "navy"), ("темносин", "navy"),
        ("син", "blue"), ("фиолетов", "purple"), ("сиренев", "violet"), ("лилов", "violet"), ("розов", "pink"),
        ("коричнев", "brown"), ("бежев", "beige"), ("бел", "white"), ("сер", "gray"), ("чёрн", "black"), ("черн", "black"),
    ]

    /// What can follow a stem: "красный", "красным", "красную", "красное"…
    private static let endings: Set<String> = [
        "ый", "ий", "ой", "ая", "яя", "ое", "ее", "ые", "ие", "ым", "им", "ом", "ем", "ую", "юю", "ого", "его",
        "ыми", "ими", "ых", "их", "ей",
    ]
}

// MARK: - Recolouring

/// Repaints one part of a picture in another colour, keeping its folds, shadows and highlights:
/// lightness keeps its ups and downs around a new average, and the colour follows the lightness.
public enum Recolorer {
    public static func recolor(_ image: CGImage, part: PartMask, to colour: PaintColor) -> CGImage? {
        guard var picture = RGBAImage(image), let bounds = part.bounds else { return nil }
        let width = picture.width, height = picture.height
        let target = colour.lab

        // Mask value for a picture pixel, read smoothly from the small mask so the edge is soft.
        func coverage(_ x: Int, _ y: Int) -> Float {
            let mx = (Float(x) + 0.5) * Float(part.width) / Float(width) - 0.5
            let my = (Float(y) + 0.5) * Float(part.height) / Float(height) - 0.5
            let x0 = min(max(Int(mx.rounded(.down)), 0), part.width - 1), y0 = min(max(Int(my.rounded(.down)), 0), part.height - 1)
            let x1 = min(x0 + 1, part.width - 1), y1 = min(y0 + 1, part.height - 1)
            let tx = min(max(mx - Float(x0), 0), 1), ty = min(max(my - Float(y0), 0), 1)
            func value(_ x: Int, _ y: Int) -> Float { Float(part.alpha[y * part.width + x]) / 255 }
            let top = value(x0, y0) * (1 - tx) + value(x1, y0) * tx
            let bottom = value(x0, y1) * (1 - tx) + value(x1, y1) * tx
            return top * (1 - ty) + bottom * ty
        }

        // Pixels of the picture the part may touch, one mask pixel wider for the soft edge.
        let margin = 2.0 / Double(min(part.width, part.height))
        let minX = max(Int((bounds.minX - margin) * Double(width)), 0)
        let maxX = min(Int((bounds.maxX + margin) * Double(width)), width - 1)
        let minY = max(Int((1 - bounds.maxY - margin) * Double(height)), 0)
        let maxY = min(Int((1 - bounds.minY + margin) * Double(height)), height - 1)
        guard minX <= maxX, minY <= maxY else { return nil }

        // The part's average lightness.
        var sum: Float = 0, weight: Float = 0
        for y in stride(from: minY, through: maxY, by: 2) {
            for x in stride(from: minX, through: maxX, by: 2) {
                let alpha = coverage(x, y)
                guard alpha > 0.5 else { continue }
                let index = (y * width + x) * 4
                sum += Lab(red: picture.pixels[index], green: picture.pixels[index + 1], blue: picture.pixels[index + 2]).l * alpha
                weight += alpha
            }
        }
        guard weight > 0 else { return nil }
        let mean = sum / weight

        for y in minY...maxY {
            for x in minX...maxX {
                let alpha = coverage(x, y)
                guard alpha > 0.01 else { continue }
                let index = (y * width + x) * 4
                let old = Lab(red: picture.pixels[index], green: picture.pixels[index + 1], blue: picture.pixels[index + 2])
                let (r, g, b) = repaint(old, mean: mean, to: target).rgb
                picture.pixels[index] = blend(picture.pixels[index], r, alpha)
                picture.pixels[index + 1] = blend(picture.pixels[index + 1], g, alpha)
                picture.pixels[index + 2] = blend(picture.pixels[index + 2], b, alpha)
            }
        }
        return picture.cgImage
    }

    /// One pixel of the part in the new colour.
    static func repaint(_ pixel: Lab, mean: Float, to target: Lab) -> Lab {
        // Shading a bit stronger than before, around a lightness most of the way to the new colour's.
        let l = min(max(mean + (pixel.l - mean) * 1.15 + (target.l - mean) * 0.6, 0), 100)
        // Shadows have less colour, highlights a little more.
        let shade = pow(min(max(pixel.l / max(mean, 1), 0.35), 1.25), 1.2)
        let strength = 0.8 * shade
        return Lab(l: l, a: target.a * strength, b: target.b * strength)
    }

    private static func blend(_ old: UInt8, _ new: UInt8, _ alpha: Float) -> UInt8 {
        UInt8((Float(old) * (1 - alpha) + Float(new) * alpha).rounded())
    }

    /// Writes a PNG.
    public static func write(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}

extension Recolorer {
    /// Repaints `part` of the picture at `source` and writes the result as a PNG to `destination`, at the picture's own size.
    public static func recolor(fileAt source: URL, part: PartMask, to colour: PaintColor, writingTo destination: URL) throws {
        let image = try ImageLoader.load(source, maxPixelSize: 8192)
        guard let painted = recolor(image, part: part, to: colour) else { throw EditError.pictureUnreadable }
        try write(painted, to: destination)
    }
}
