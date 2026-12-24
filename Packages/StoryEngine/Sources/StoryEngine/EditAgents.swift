import Foundation

/// A language model that turns a request into edits. It gets text and answers with text;
/// `EditPlan` reads the answer, so every model works by the same rules.
public protocol EditAgent: Sendable {
    func answer(_ request: String, instructions: String) async throws -> String
}

extension EditAgent {
    public func plan(for phrase: String, context: EditContext) async throws -> EditPlan {
        let request = EditPrompt.request(phrase, context: context)
        let first = try await answer(request, instructions: EditPrompt.instructions)
        if first.contains("{"), let plan = try? EditPlan.parse(first) { return plan }
        // A small model sometimes breaks the JSON or forgets it; one reminder is usually enough.
        try Task.checkCancellation()
        return try EditPlan.parse(try await answer(request + "\n\nAnswer with the JSON object only.",
                                                   instructions: EditPrompt.instructions))
    }
}

public enum AgentError: LocalizedError, Equatable {
    case needsKey(String)
    case needsSignIn
    case planLimitReached
    case planNotEligible
    case unavailable
    case incomplete(String)
    case server(status: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .needsKey(let provider): "\(provider) needs an API key: Settings → Voice."
        case .needsSignIn: "Sign in with ChatGPT first: Settings → Voice."
        case .planLimitReached:
            "Your ChatGPT plan's limit is used up for now. See chatgpt.com/settings/usage, or pick another agent in Settings → Voice."
        case .planNotEligible:
            "This ChatGPT account can't be used in other apps. Pick another agent in Settings → Voice."
        case .unavailable: "The service is busy. Try again in a minute."
        case .incomplete(let reason): "The answer was cut off (\(reason)). Try again."
        case .server(let status, let message):
            message.isEmpty ? "The service answered with error \(status)." : message
        }
    }

    /// Reads the error body both OpenAI and Google send: `{"error": {"message": …, "code": …}}`.
    static func read(status: Int, body: Data) -> AgentError {
        let error = JSONValue(String(decoding: body, as: UTF8.self))?["error"]
        return read(status: status, code: error?["code"]?.string ?? "", message: error?["message"]?.string ?? "")
    }

    static func read(status: Int, code: String, message: String) -> AgentError {
        switch code {
        case "subscription_sharing_usage_limit_exceeded": .planLimitReached
        case "subscription_sharing_user_not_eligible": .planNotEligible
        case "subscription_sharing_invalid_user": .needsSignIn
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable": .unavailable
        default: status == 503 ? .unavailable : .server(status: status, message: String(message.prefix(300)))
        }
    }
}

// MARK: - OpenAI

/// ChatGPT through OpenAI's Responses API. The user's ChatGPT plan pays (a "Sign in with ChatGPT" token) or
/// their API key does. The plan accepts only the fields used here: no storage, streaming, text in.
/// https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations
public struct OpenAIAgent: EditAgent {
    /// The cheapest current model; an edit costs far less than a cent.
    public static let defaultModel = "gpt-6-luna"

    public let model: String
    /// Gives the token for a request; true asks for a new one, because the last was refused.
    private let token: @Sendable (_ renew: Bool) async throws -> String
    private let session: URLSession

    public init(model: String, session: URLSession = .shared, token: @escaping @Sendable (_ renew: Bool) async throws -> String) {
        self.model = model
        self.session = session
        self.token = token
    }

    public func answer(_ request: String, instructions: String) async throws -> String {
        var renewed = false
        var thinksBriefly = true
        while true {
            let (data, response) = try await session.data(for: Self.request(
                request, instructions: instructions, model: model, token: try await token(renewed),
                thinksBriefly: thinksBriefly))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            switch status {
            case 200..<300:
                return try Self.text(fromEvents: String(decoding: data, as: UTF8.self))
            case 401 where !renewed:
                renewed = true
            case 400 where thinksBriefly:
                // A model without this option refuses the request; without it the model decides by itself.
                thinksBriefly = false
            default:
                throw AgentError.read(status: status, body: data)
            }
        }
    }

    static func request(_ text: String, instructions: String, model: String, token: String,
                        thinksBriefly: Bool = true) -> URLRequest {
        var body: [String: JSONValue] = [
            "model": .string(model),
            "instructions": .string(instructions),
            "input": [["role": "user", "content": .string(text)]],
            "store": false,
            "stream": true,
        ]
        if thinksBriefly { body["reasoning"] = ["effort": "low"] }
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = Data(JSONValue.object(body).description.utf8)
        return request
    }

    /// The answer from the whole event stream. Only `response.completed` means that nothing is missing.
    static func text(fromEvents stream: String) throws -> String {
        var text = ""
        for line in stream.split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            guard let event = JSONValue(String(line.dropFirst("data:".count))) else { continue }
            switch event["type"]?.string {
            case "response.output_text.delta":
                text += event["delta"]?.string ?? ""
            case "response.completed":
                return text
            case "response.incomplete":
                throw AgentError.incomplete(event["response"]?["incomplete_details"]?["reason"]?.string ?? "unknown reason")
            case "response.failed":
                let error = event["response"]?["error"]
                throw AgentError.read(status: 0, code: error?["code"]?.string ?? "", message: error?["message"]?.string ?? "")
            case "error":
                let error = event["error"] ?? event
                throw AgentError.read(status: 0, code: error["code"]?.string ?? "", message: error["message"]?.string ?? "")
            default:
                break
            }
        }
        throw AgentError.incomplete("the connection closed")
    }

    // MARK: Models of a ChatGPT plan

    /// A model the signed-in ChatGPT plan can use.
    public struct PlanModel: Codable, Hashable, Identifiable, Sendable {
        public var id: String
        public var title: String
    }

    /// `GET /v1/models` with a ChatGPT plan's token lists the plan's own models.
    public static func planModels(token: String, session: URLSession = .shared) async throws -> [PlanModel] {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw AgentError.read(status: status, body: data) }
        return planModels(from: data)
    }

    static func planModels(from data: Data) -> [PlanModel] {
        (JSONValue(String(decoding: data, as: UTF8.self))?["models"]?.array ?? []).compactMap { model in
            guard model["visibility"]?.string == "list", let id = model["slug"]?.string else { return nil }
            return PlanModel(id: id, title: model["display_name"]?.string ?? id)
        }
    }
}

// MARK: - Gemini

/// Google Gemini with an API key (a Gemini subscription doesn't cover other apps).
/// https://ai.google.dev/api/generate-content
public struct GeminiAgent: EditAgent {
    public static let models: [(id: String, title: String)] = [
        ("gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite · fast, has a free tier"),
        ("gemini-3.8-flash", "Gemini 3.8 Flash · smarter"),
    ]
    public static let defaultModel = models[0].id

    public let model: String
    private let apiKey: String
    private let session: URLSession

    public init(model: String, apiKey: String, session: URLSession = .shared) {
        self.model = model
        self.apiKey = apiKey
        self.session = session
    }

    public func answer(_ request: String, instructions: String) async throws -> String {
        guard !apiKey.isEmpty else { throw AgentError.needsKey("Gemini") }
        let (data, response) = try await session.data(for: Self.request(request, instructions: instructions,
                                                                        model: model, apiKey: apiKey))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw AgentError.read(status: status, body: data) }
        return try Self.text(from: data)
    }

    static func request(_ text: String, instructions: String, model: String, apiKey: String) -> URLRequest {
        let body: JSONValue = [
            "systemInstruction": ["parts": [["text": .string(instructions)]]],
            "contents": [["role": "user", "parts": [["text": .string(text)]]]],
            "generationConfig": ["responseMimeType": "application/json"],
        ]
        let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            .appendingPathComponent("\(model):generateContent")
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        // In a header, so the key never ends up in a logged address.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.description.utf8)
        return request
    }

    static func text(from data: Data) throws -> String {
        let answer = JSONValue(String(decoding: data, as: UTF8.self))
        if let reason = answer?["promptFeedback"]?["blockReason"]?.string { throw AgentError.incomplete(reason) }
        let candidate = answer?["candidates"]?.array?.first
        let text = (candidate?["content"]?["parts"]?.array ?? [])
            .filter { $0["thought"]?.bool != true }
            .compactMap { $0["text"]?.string }.joined()
        guard !text.isEmpty else { throw AgentError.incomplete(candidate?["finishReason"]?.string ?? "empty answer") }
        return text
    }
}
