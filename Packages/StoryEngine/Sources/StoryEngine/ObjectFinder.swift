import CoreGraphics
import CoreVideo
import Vision

/// What is at the place the user pointed at.
public struct FoundObject: Equatable, Sendable {
    /// 0…1 of the picture, origin bottom-left.
    public var area: CGRect
    /// What Vision sees there, the best name first: "zebra", "animal", "mammal".
    public var labels: [String]
    /// The outline of what was found, when it is known: a part such as a cloak, or a whole object.
    public var mask: PartMask?

    public init(area: CGRect, labels: [String], mask: PartMask? = nil) {
        self.area = area
        self.labels = labels
        self.mask = mask
    }

    /// Vision is as sure of every general word as of the exact one, and sorts them by the alphabet: "animal", "canine",
    /// "dog", "mammal". So among the words it is surest of, the general ones go last.
    static func labels(from words: [(word: String, confidence: Float)]) -> [String] {
        let sure = words.filter { $0.confidence > 0.3 }.sorted { $0.confidence > $1.confidence }
        guard let first = sure.first else { return [] }
        let surest = sure.prefix { $0.confidence > first.confidence * 0.9 }.map(\.word)
        func rank(_ word: String) -> Int { general.firstIndex(of: word) ?? general.count }
        return Array((surest.sorted { rank($0) > rank($1) } + sure.dropFirst(surest.count).map(\.word)).prefix(5))
    }

    /// General words of Vision's vocabulary, the most general first.
    private static let general = [
        "outdoor", "land", "material", "wood processed", "structure", "machine", "conveyance", "container", "housewares",
        "recreation", "food", "plant", "animal", "people", "music", "art", "decoration", "liquid", "clothing", "furniture",
        "mammal", "arthropods", "mollusk", "reptile", "fish", "bird", "insect", "arachnid", "ungulates", "raptor",
        "canine", "feline", "adult cat", "rodent", "marsupial", "cetacean", "foliage", "flower", "tree",
        "fruit", "berry", "citrus fruit", "vegetable", "meat", "seafood", "baked goods", "dessert", "frozen dessert", "drink",
        "vehicle", "engine vehicle", "automobile", "watercraft", "aircraft", "building", "sport", "sports equipment",
        "ballgames", "games", "musical instrument", "string instrument", "brass music", "woodwind", "appliance",
        "consumer electronics", "computer", "timepiece", "tool", "utensil", "tableware", "cookware", "footwear", "headgear",
        "seat", "toy", "water body", "water", "sky"
    ]
}

/// Which object every pixel belongs to: 0 is the background, 1, 2, 3… are separate objects.
struct ObjectMap: Sendable {
    let width: Int
    let height: Int
    /// Rows from the top.
    let pixels: [UInt8]

    /// The object at `point`, or the nearest one closer than 2% of the width, because people click
    /// a little beside thin things. 0 when there is only background. `point` is 0…1 from the bottom-left.
    func label(near point: CGPoint) -> UInt8? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        let x = Int(min(max(point.x, 0), 1) * CGFloat(width)), y = Int((1 - min(max(point.y, 0), 1)) * CGFloat(height))
        let reach = max(width / 50, 1)
        var nearest: (label: UInt8, distance: Int)?
        for row in max(y - reach, 0)...min(max(y + reach, 0), height - 1) where row < height {
            for column in max(x - reach, 0)...min(max(x + reach, 0), width - 1) where column < width {
                let label = pixels[row * width + column]
                let distance = (row - y) * (row - y) + (column - x) * (column - x)
                if label != 0, distance <= reach * reach, distance < nearest?.distance ?? .max {
                    nearest = (label, distance)
                }
            }
        }
        return nearest?.label ?? 0
    }

    /// The object exactly under `point`; 0 is the background.
    func label(at point: CGPoint) -> UInt8? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        let x = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let y = min(max(Int((1 - point.y) * CGFloat(height)), 0), height - 1)
        return pixels[y * width + x]
    }

    /// Bounds of the object at `point` (see `label(near:)`), 0…1 with the origin at the bottom-left.
    func bounds(at point: CGPoint) -> CGRect? {
        guard let label = label(near: point), label != 0 else { return nil }

        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            for column in 0..<width where pixels[row * width + column] == label {
                minX = min(minX, column); maxX = max(maxX, column)
                minY = min(minY, row); maxY = max(maxY, row)
            }
        }
        let w = CGFloat(width), h = CGFloat(height)
        return CGRect(x: CGFloat(minX) / w, y: 1 - CGFloat(maxY + 1) / h,
                      width: CGFloat(maxX - minX + 1) / w, height: CGFloat(maxY - minY + 1) / h)
    }
}

/// Finds the object under a click with Vision, on this Mac. The objects of the last picture are remembered,
/// so only the first click in a picture takes a moment.
public actor ObjectFinder {
    private var last: (image: CGImage, map: ObjectMap?)?

    public init() {}

    /// The object at `point`; without a clear one, the surroundings, `reach` of the picture wide and high.
    public func object(at point: CGPoint, in image: CGImage, reach: CGSize) -> FoundObject {
        if last?.image !== image { last = (image, Self.map(of: image)) }
        let around = CGRect(x: point.x - reach.width / 2, y: point.y - reach.height / 2,
                            width: reach.width, height: reach.height)
        return object(in: last?.map?.bounds(at: point) ?? around, of: image)
    }

    /// The part under a click: a cloak rather than the whole hero. When the click is already inside
    /// `selected`, the whole object instead, so a second click widens the selection.
    public func part(at point: CGPoint, in image: CGImage, selected: PartMask? = nil) -> FoundObject {
        if last?.image !== image { last = (image, Self.map(of: image)) }
        let map = last?.map
        var mask: PartMask?
        if let selected, selected.contains(point), let map, let object = PartFinder.object(at: point, objects: map),
           object != selected {
            mask = object
        } else {
            mask = PartFinder.part(at: point, in: image, objects: map)
        }
        // A click that found nothing (a lone pixel) is a place, not a part.
        if let found = mask, found.coverage < 0.0005 { mask = nil }
        guard let mask, let area = mask.bounds else {
            return object(at: point, in: image, reach: CGSize(width: 0.2, height: 0.2))
        }
        return FoundObject(area: area, labels: Self.labels(for: area, in: image), mask: mask)
    }

    /// The circled `area` as it is, with names for what's in it.
    public func object(in area: CGRect, of image: CGImage) -> FoundObject {
        let area = area.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !area.isNull, !area.isEmpty else { return FoundObject(area: .zero, labels: []) }
        return FoundObject(area: area, labels: Self.labels(for: area, in: image))
    }

    private static func map(of image: CGImage) -> ObjectMap? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil, let mask = request.results?.first?.instanceMask,
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent8 else { return nil }
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let rowBytes = CVPixelBufferGetBytesPerRow(mask)
        var pixels: [UInt8] = []
        pixels.reserveCapacity(width * height)
        for row in 0..<height {
            pixels.append(contentsOf: UnsafeRawBufferPointer(start: base + row * rowBytes, count: width))
        }
        return ObjectMap(width: width, height: height, pixels: pixels)
    }

    private static func labels(for area: CGRect, in image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        request.regionOfInterest = area
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }
        return FoundObject.labels(from: (request.results ?? []).map {
            ($0.identifier.replacingOccurrences(of: "_", with: " "), $0.confidence)
        })
    }
}
