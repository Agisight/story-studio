import CoreGraphics

public enum OutputFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case landscape16x9 = "16x9"
    case portrait9x16 = "9x16"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .landscape16x9: "16:9"
        case .portrait9x16: "9:16"
        }
    }

    /// 1080p in both orientations.
    public var size: CGSize {
        switch self {
        case .landscape16x9: CGSize(width: 1920, height: 1080)
        case .portrait9x16: CGSize(width: 1080, height: 1920)
        }
    }

    public var aspect: CGFloat { size.width / size.height }
    public var isPortrait: Bool { size.height > size.width }
}
