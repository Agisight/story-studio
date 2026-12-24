import Foundation

/// Turns a generator's console output (tqdm bars, Hugging Face downloads, plain log lines)
/// into a phase, a fraction and the time left, so the app can show a real progress bar.
public struct GenerationProgress: Sendable, Equatable {
    public enum Phase: Int, Sendable, Comparable {
        case starting, uploading, downloading, loading, generating, decoding, saving

        public static func < (a: Phase, b: Phase) -> Bool { a.rawValue < b.rawValue }

        public var title: String {
            switch self {
            case .starting: "Starting"
            case .uploading: "Uploading the picture"
            case .downloading: "Downloading the model (first time only)"
            case .loading: "Loading the model"
            case .generating: "Animating"
            case .decoding: "Decoding frames"
            case .saving: "Saving the clip"
            }
        }
    }

    public var phase: Phase = .starting
    /// 0…1 within the current phase, when the tool reports it.
    public var fraction: Double?
    /// "12/30" steps or "1.2G/4.5G" bytes.
    public var detail: String?
    /// Seconds left in the current phase, from tqdm's `[elapsed<remaining]`.
    public var remaining: TimeInterval?
    public let started: Date

    public init(started: Date = Date()) {
        self.started = started
    }

    /// Reads one output line; lines that say nothing about progress (warnings, paths) are ignored.
    public mutating func consume(_ line: String) {
        let lower = line.lowercased()
        if lower.contains("warn") || lower.hasPrefix("file \"") || lower.hasPrefix("traceback") { return }

        let percent = Self.firstMatch(#"(\d{1,3}(?:\.\d+)?)%"#, in: line).flatMap { Double($0[0]) }
        var detected = Self.phase(of: lower)
        // A bare tqdm bar with no label, before anything else ran, is the denoising loop.
        if detected == nil, percent != nil, phase <= .loading { detected = .generating }
        if let detected, detected != phase {
            phase = detected
            fraction = nil
            detail = nil
            remaining = nil
        }
        guard detected != nil || percent != nil else { return }

        if let percent { fraction = min(max(percent / 100, 0), 1) }
        if let counts = Self.firstMatch(#"(\d+(?:\.\d+)?[kMGT]?B?)/(\d+(?:\.\d+)?[kMGT]?B?)\s*\["#, in: line) {
            detail = "\(counts[0])/\(counts[1])"
            if percent == nil, let done = Double(counts[0]), let total = Double(counts[1]), total > 0 {
                fraction = min(done / total, 1)
            }
        }
        if let time = Self.firstMatch(#"<(?:(\d+):)?(\d{1,2}):(\d{2})"#, in: line) {
            let hours = Double(time[0]) ?? 0
            remaining = hours * 3600 + (Double(time[1]) ?? 0) * 60 + (Double(time[2]) ?? 0)
        }
    }

    static func phase(of line: String) -> Phase? {
        func has(_ words: String...) -> Bool { words.contains { line.contains($0) } }
        if has("upload") { return .uploading }
        if has("fetching", "download", ".safetensors", "huggingface", "snapshot") { return .downloading }
        if has("decod", "vae") { return .decoding }
        if has("saving", "saved", "writing", "export", ".mp4") { return .saving }
        if has("denois", "sampling", "generat", "inference", "step", "in the cloud") { return .generating }
        if has("loading", "load ") { return .loading }
        return nil
    }

    /// Capture groups of the first match ("" for groups that didn't take part).
    static func firstMatch(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
}
