import Foundation

// MARK: - Cloud: Veo 3.1 (Gemini API)

/// Google's Veo through the Gemini API (https://ai.google.dev/gemini-api/docs/veo).
/// Start frame and, optionally, an end frame. Request shape matches the google-genai SDK's
/// Gemini Developer API converter: `instances[0].image = {bytesBase64Encoded, mimeType}`.
public struct GeminiVideoAnimator: SceneAnimator {
    public var apiKey: String
    public var model: String

    public init(apiKey: String, model: String = GeminiVideoAnimator.defaultModel) {
        self.apiKey = apiKey
        self.model = model
    }

    public static let defaultModel = "veo-3.1-lite-generate-preview"
    static let base = URL(string: "https://generativelanguage.googleapis.com/v1beta/")!

    public var supportsEndFrame: Bool { true }

    /// Veo makes 4, 6 or 8 second clips.
    static func duration(for seconds: Double) -> Int {
        [4, 6, 8].min { abs(Double($0) - seconds) < abs(Double($1) - seconds) } ?? 8
    }

    static func image(_ url: URL) throws -> [String: Any] {
        let uri = try GrokVideoAnimator.dataURI(for: url)
        return ["bytesBase64Encoded": String(uri.dropFirst("data:image/jpeg;base64,".count)), "mimeType": "image/jpeg"]
    }

    public func animate(_ request: AnimationRequest, status: @escaping @Sendable (String) -> Void) async throws {
        guard !apiKey.isEmpty else { throw AnimationError.notConfigured("Add a Gemini API key in Settings → Animation.") }

        status("Uploading picture…")
        var instance: [String: Any] = ["prompt": request.prompt, "image": try Self.image(request.image)]
        if let end = request.endImage { instance["lastFrame"] = try Self.image(end) }
        let body: [String: Any] = [
            "instances": [instance],
            "parameters": [
                "aspectRatio": request.aspect >= 1 ? "16:9" : "9:16",
                "durationSeconds": Self.duration(for: request.duration),
                "personGeneration": "allow_adult",
            ],
        ]
        var post = URLRequest(url: Self.base.appendingPathComponent("models/\(model):predictLongRunning"))
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        post.httpBody = try JSONSerialization.data(withJSONObject: body)
        let created = try await json(for: post)
        guard let name = created["name"] as? String else { throw AnimationError.server("Unexpected answer: \(created)") }

        let started = Date()
        while true {
            try await Task.sleep(nanoseconds: 8_000_000_000)
            var poll = URLRequest(url: Self.base.appendingPathComponent(name))
            poll.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let result = try await json(for: poll)
            if let error = result["error"] as? [String: Any] {
                throw AnimationError.server("Veo failed: \(error["message"] as? String ?? "\(error)")")
            }
            guard result["done"] as? Bool == true else {
                status("Generating in the cloud… \(Int(Date().timeIntervalSince(started))) s")
                continue
            }
            let answer = (result["response"] as? [String: Any])?["generateVideoResponse"] as? [String: Any]
            let samples = answer?["generatedSamples"] as? [[String: Any]] ?? []
            guard let link = (samples.first?["video"] as? [String: Any])?["uri"] as? String, let url = URL(string: link) else {
                let reasons = (answer?["raiMediaFilteredReasons"] as? [String])?.joined(separator: " ")
                throw AnimationError.server(reasons.map { "Google's safety filter blocked this clip: \($0)" }
                                            ?? "No video in the answer: \(result)")
            }
            status("Saving the clip…")
            var download = URLRequest(url: url)
            download.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let (file, response) = try await URLSession.shared.download(for: download)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else { throw AnimationError.server("Couldn't download the clip (\(code)).") }
            try? FileManager.default.removeItem(at: request.output)
            try FileManager.default.moveItem(at: file, to: request.output)
            return
        }
    }

    private func json(for request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw AnimationError.server(Self.explain(code: code, body: String(decoding: data, as: UTF8.self)))
        }
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Turns Google's error answers into what to do next.
    static func explain(code: Int, body: String) -> String {
        let lower = body.lowercased()
        if code == 400, lower.contains("api key not valid") || lower.contains("api_key_invalid") {
            return "Google doesn't accept this API key. Create one at aistudio.google.com/apikey and paste it again."
        }
        if code == 429 || lower.contains("billing") || lower.contains("quota") {
            return "Veo needs a Gemini API key with billing turned on (there is no free tier for video). Open aistudio.google.com, Settings → Billing, set up a paid plan, then try again.\n\nGoogle answered \(code): \(body)"
        }
        if code == 404 { return "Google doesn't know the model name in Settings → Animation. Pick one from the list.\n\n\(body)" }
        return "Google answered \(code): \(body)"
    }
}
