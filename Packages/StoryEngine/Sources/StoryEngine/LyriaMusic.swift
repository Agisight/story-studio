import AVFoundation
import Foundation

/// Music from Google's Lyria through the Gemini API (https://ai.google.dev/gemini-api/docs/music-generation),
/// paid per track with the user's own Gemini API key. One request, one answer: `POST /v1beta/interactions`
/// with the model and a text prompt; the audio comes back base64-encoded in
/// `steps[type == "model_output"].content[type == "audio"].data`.
public struct LyriaMusic: Sendable {
    public enum Model: String, CaseIterable, Identifiable, Sendable {
        /// Always 30 seconds: enough for music that loops under a story.
        case clip = "lyria-3-clip-preview"
        /// A whole song, a couple of minutes long (length follows the prompt).
        case song = "lyria-3.5"

        public var id: String { rawValue }

        public var title: String { self == .clip ? "30 s clip" : "Full song" }

        /// US dollars per track, from Google's price list (checked 2026-12-24). No free tier.
        public var price: Double { self == .clip ? 0.04 : 0.08 }

        public var priceText: String { String(format: "$%.2f", price) }
    }

    public var apiKey: String
    public var model: Model
    public var session: URLSession

    static let endpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!
    /// The API version the docs' REST examples ask for.
    static let revision = "2026-05-20"

    public init(apiKey: String, model: Model = .clip, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
    }

    /// Lyria sings unless told not to: music under narration should have no voice.
    public static func prompt(from text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("vocal") || lower.contains("lyrics") || lower.contains("sing") { return trimmed }
        return trimmed + (trimmed.hasSuffix(".") ? "" : ".") + " Instrumental only, no vocals."
    }

    public func request(prompt: String) throws -> URLRequest {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.revision, forHTTPHeaderField: "Api-Revision")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model.rawValue,
            "input": Self.prompt(from: prompt),
        ])
        return request
    }

    /// Makes one track and saves it into `<story>/Sounds/`. Returns the scene sound, credited to Lyria.
    public func make(prompt: String, storyFolder: URL) async throws -> SceneSound {
        guard !apiKey.isEmpty else { throw LyriaError.noKey }
        let (data, response) = try await session.data(for: request(prompt: prompt))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw LyriaError.server(status, Self.message(in: data)) }
        let audio = try Self.audio(in: data)
        let file = GeneratedSound.fileURL(in: storyFolder, prompt: prompt, fileExtension: audio.fileExtension)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try audio.data.write(to: file)
        var duration: Double = model == .clip ? 30 : 120
        if let loaded = try? await AVURLAsset(url: file).load(.duration).seconds, loaded.isFinite, loaded > 0 {
            duration = loaded
        }
        let credit = SoundCredit(title: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                 author: model == .clip ? "Lyria 3 Clip" : "Lyria 3.5", source: "Gemini API",
                                 pageURL: URL(string: "https://ai.google.dev/gemini-api/docs/music-generation"),
                                 license: .lyria)
        return SceneSound(fileURL: file, duration: duration, volume: 0.35, loops: true, credit: credit)
    }

    /// The first audio block of the answer, decoded. The file type is read from the bytes themselves
    /// (MP3 by default, WAV when asked), since the docs don't promise a MIME type field.
    static func audio(in data: Data) throws -> (data: Data, fileExtension: String) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw LyriaError.noAudio(nil) }
        let steps = root["steps"] as? [[String: Any]] ?? []
        let blocks = steps.filter { ($0["type"] as? String) == "model_output" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            // Older answers listed the blocks under "outputs".
            + (root["outputs"] as? [[String: Any]] ?? [])
        guard let block = blocks.first(where: { ($0["type"] as? String) == "audio" }),
              let base64 = block["data"] as? String,
              let audio = Data(base64Encoded: base64, options: .ignoreUnknownCharacters), !audio.isEmpty
        else {
            let text = blocks.compactMap { $0["text"] as? String }.joined(separator: " ")
            throw LyriaError.noAudio(text.isEmpty ? nil : text)
        }
        return (audio, fileExtension(of: audio, mimeType: block["mime_type"] as? String ?? block["mimeType"] as? String))
    }

    static func fileExtension(of audio: Data, mimeType: String?) -> String {
        if audio.starts(with: Array("RIFF".utf8)) { return "wav" }
        if audio.starts(with: Array("ID3".utf8)) || audio.first == 0xFF { return "mp3" }
        if let mimeType, mimeType.contains("wav") { return "wav" }
        return "mp3"
    }

    static func message(in data: Data) -> String? {
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (root?["error"] as? [String: Any])?["message"] as? String
    }
}

public enum LyriaError: LocalizedError {
    case noKey
    case server(Int, String?)
    case noAudio(String?)

    public var errorDescription: String? {
        switch self {
        case .noKey: "Add a Gemini API key in Settings → Animation."
        case .server(let code, let message): "Gemini answered \(code)" + (message.map { ": \($0)" } ?? ".")
        case .noAudio(let text): "Lyria sent no music" + (text.map { ": \($0)" } ?? ". Try other words.")
        }
    }
}
