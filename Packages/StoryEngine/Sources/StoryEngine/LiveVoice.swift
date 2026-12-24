import Foundation

/// Cloud models for a live conversation: they hear the microphone, answer aloud and edit the story.
/// Off by default, because every minute costs money.
public enum LiveProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case openAI
    case gemini

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .openAI: "OpenAI Realtime"
        case .gemini: "Gemini Live"
        }
    }

    public var models: [String] {
        switch self {
        case .openAI: ["gpt-realtime-2.1", "gpt-realtime-2.1-mini"]
        case .gemini: ["gemini-3.8-live"]
        }
    }

    /// Prices of December 2026 for a minute of the user's speech and of the agent's, without the text it reads.
    public static func price(of model: String) -> String {
        switch model {
        case "gpt-realtime-2.1": "about $0.02 a minute while you speak, $0.08 while it speaks"
        case "gpt-realtime-2.1-mini": "about $0.006 a minute while you speak, $0.024 while it speaks; follows requests less reliably"
        case "gemini-3.8-live": "about $0.005 a minute while you speak, $0.018 while it speaks; has a free tier"
        default: "see the provider's price list"
        }
    }

    /// Sound is 16-bit mono PCM both ways.
    public var microphoneRate: Double { self == .openAI ? 24_000 : 16_000 }
    public static let voiceRate = 24_000.0
}

/// The agent wants something done: `look_at_story` or `edit_story`.
public struct LiveCall: Equatable, Sendable {
    public var id: String
    public var name: String
    public var arguments: JSONValue
}

public enum LiveEvent: Equatable, Sendable {
    /// The conversation is set up: the microphone can be sent.
    case ready
    /// The user's words. `isWhole` replaces what was heard so far; otherwise it's the next piece.
    case heard(String, isWhole: Bool)
    /// The next piece of the agent's words.
    case said(String)
    /// The next piece of the agent's voice.
    case voice(Data)
    /// The user started to speak over the agent.
    case interrupted
    case calls([LiveCall])
    case turnEnded
    /// The server will close the conversation soon.
    case ending
    case problem(String)
}

/// The messages of a live conversation, the same for both providers from the app's side.
/// OpenAI: https://developers.openai.com/api/docs/guides/realtime-websocket
/// Gemini: https://ai.google.dev/api/live
public struct LiveConversation: Sendable {
    public let provider: LiveProvider
    public let model: String

    public init(provider: LiveProvider, model: String) {
        self.provider = provider
        self.model = model
    }

    public static let lookTool = "look_at_story"
    public static let editTool = "edit_story"

    // MARK: To the server

    public func connection(apiKey: String) -> URLRequest {
        switch provider {
        case .openAI:
            var address = URLComponents(string: "wss://api.openai.com/v1/realtime")!
            address.queryItems = [URLQueryItem(name: "model", value: model)]
            var request = URLRequest(url: address.url!, timeoutInterval: 20)
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            return request
        case .gemini:
            // Google's documented way: the key is part of the address (the connection itself is encrypted).
            var address = URLComponents(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent")!
            address.queryItems = [URLQueryItem(name: "key", value: apiKey)]
            return URLRequest(url: address.url!, timeoutInterval: 20)
        }
    }

    /// The first message: who the agent is, what it can do and how sound is sent.
    public func setup(story: String) -> JSONValue {
        let instructions = JSONValue.string(Self.instructions(story: story))
        switch provider {
        case .openAI:
            let format: JSONValue = ["type": "audio/pcm", "rate": 24_000]
            return ["type": "session.update", "session": [
                "type": "realtime",
                "instructions": instructions,
                "output_modalities": ["audio"],
                "audio": [
                    "input": ["format": format, "transcription": ["model": "gpt-transcribe"],
                              "noise_reduction": ["type": "far_field"], "turn_detection": ["type": "semantic_vad"]],
                    "output": ["format": format, "voice": "marin"],
                ],
                "tools": .array(tools),
                "tool_choice": "auto",
                // Every answer is billed with the whole conversation before it, so old parts are dropped.
                "truncation": ["type": "retention_ratio", "retention_ratio": 0.8,
                               "token_limits": ["post_instructions": 8_000]],
            ]]
        case .gemini:
            return ["setup": [
                "model": .string("models/\(model)"),
                "generationConfig": ["responseModalities": ["AUDIO"]],
                "systemInstruction": ["parts": [["text": instructions]]],
                "tools": [["functionDeclarations": .array(tools)]],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
            ]]
        }
    }

    /// A piece of the microphone's sound: 16-bit mono PCM at `provider.microphoneRate`.
    public func microphone(_ pcm: Data) -> JSONValue {
        let audio = JSONValue.string(pcm.base64EncodedString())
        switch provider {
        case .openAI: return ["type": "input_audio_buffer.append", "audio": audio]
        case .gemini: return ["realtimeInput": ["audio": ["data": audio, "mimeType": "audio/pcm;rate=16000"]]]
        }
    }

    /// Sent when the microphone pauses, so Gemini doesn't wait for the rest of a phrase.
    public var microphonePaused: JSONValue? {
        provider == .gemini ? ["realtimeInput": ["audioStreamEnd": true]] : nil
    }

    /// Something typed instead of spoken.
    public func typed(_ text: String) -> [JSONValue] {
        switch provider {
        case .openAI:
            [["type": "conversation.item.create", "item": [
                "type": "message", "role": "user", "content": [["type": "input_text", "text": .string(text)]],
            ]], ["type": "response.create"]]
        case .gemini:
            [["realtimeInput": ["text": .string(text)]]]
        }
    }

    /// What came of the agent's calls; it then goes on speaking.
    public func results(_ results: [(call: LiveCall, result: JSONValue)]) -> [JSONValue] {
        switch provider {
        case .openAI:
            results.map { call, result in
                ["type": "conversation.item.create", "item": [
                    "type": "function_call_output", "call_id": .string(call.id), "output": .string(result.description),
                ]]
            } + [["type": "response.create"]]
        case .gemini:
            [["toolResponse": ["functionResponses": .array(results.map { call, result in
                ["id": .string(call.id), "name": .string(call.name), "response": result]
            })]]]
        }
    }

    /// Stops an answer the user doesn't want to hear to the end.
    public var cancelAnswer: JSONValue? {
        provider == .openAI ? ["type": "response.cancel"] : nil
    }

    // MARK: From the server

    public func events(from message: String) -> [LiveEvent] {
        guard let message = JSONValue(message) else { return [] }
        return provider == .openAI ? openAIEvents(message) : geminiEvents(message)
    }

    private func openAIEvents(_ event: JSONValue) -> [LiveEvent] {
        switch event["type"]?.string {
        case "session.updated":
            return [.ready]
        case "input_audio_buffer.speech_started":
            return [.interrupted]
        case "conversation.item.input_audio_transcription.completed":
            return event["transcript"]?.string.map { [.heard($0, isWhole: true)] } ?? []
        case "response.output_audio.delta":
            return event["delta"]?.string.flatMap { Data(base64Encoded: $0) }.map { [.voice($0)] } ?? []
        case "response.output_audio_transcript.delta", "response.output_text.delta":
            return event["delta"]?.string.map { [.said($0)] } ?? []
        case "response.done":
            // The user spoke over the answer or stopped it: a call in it may be cut in half.
            if event["response"]?["status"]?.string == "cancelled" { return [.turnEnded] }
            // Calls are taken from the finished answer: results may be sent only after it.
            let calls = (event["response"]?["output"]?.array ?? []).compactMap { item -> LiveCall? in
                guard item["type"]?.string == "function_call", let id = item["call_id"]?.string,
                      let name = item["name"]?.string else { return nil }
                return LiveCall(id: id, name: name, arguments: item["arguments"]?.string.flatMap { JSONValue($0) } ?? .null)
            }
            if !calls.isEmpty { return [.calls(calls)] }
            if event["response"]?["status"]?.string == "failed" {
                let message = event["response"]?["status_details"]?["error"]?["message"]?.string
                return [.problem(message ?? "The agent couldn't answer."), .turnEnded]
            }
            return [.turnEnded]
        case "error":
            // Stopping an answer that has just ended by itself is fine.
            if event["error"]?["code"]?.string == "response_cancel_not_active" { return [] }
            return [.problem(event["error"]?["message"]?.string ?? "The agent reported an error.")]
        default:
            return []
        }
    }

    private func geminiEvents(_ message: JSONValue) -> [LiveEvent] {
        var events: [LiveEvent] = []
        if message["setupComplete"] != nil { events.append(.ready) }
        if let content = message["serverContent"] {
            if content["interrupted"]?.bool == true { events.append(.interrupted) }
            if let text = content["inputTranscription"]?["text"]?.string { events.append(.heard(text, isWhole: false)) }
            if let text = content["outputTranscription"]?["text"]?.string { events.append(.said(text)) }
            for part in content["modelTurn"]?["parts"]?.array ?? [] {
                if let sound = part["inlineData"]?["data"]?.string.flatMap({ Data(base64Encoded: $0) }) {
                    events.append(.voice(sound))
                }
            }
            if content["turnComplete"]?.bool == true { events.append(.turnEnded) }
        }
        let calls = (message["toolCall"]?["functionCalls"]?.array ?? []).compactMap { call -> LiveCall? in
            guard let id = call["id"]?.string, let name = call["name"]?.string else { return nil }
            return LiveCall(id: id, name: name, arguments: call["args"] ?? .null)
        }
        if !calls.isEmpty { events.append(.calls(calls)) }
        if message["goAway"] != nil { events.append(.ending) }
        return events
    }

    // MARK: What the agent knows

    static func instructions(story: String) -> String {
        """
        You are the voice assistant of Story Studio, an editor of illustrated video stories. The user talks to you \
        while looking at the preview and pointing at things in it.
        Speak the user's language. Be brief: one short sentence, no lists.
        To change the story call \(editTool). Before an edit that depends on what is on screen, on the texts, on emoji \
        ids or on words like "this" and "here", call \(lookTool): the user may have pointed at something new.
        Afterwards say in a few words what changed or what went wrong. If a request is unclear, ask one short question. \
        If the edits below can't do it, say so.
        Edits:
        \(EditPrompt.commands)
        Rules:
        \(EditPrompt.rules)
        The story when the conversation started:
        \(story)
        """
    }

    private var tools: [JSONValue] {
        // Both take a JSON schema; Gemini writes the types in capitals.
        func type(_ name: String) -> JSONValue { .string(provider == .openAI ? name : name.uppercased()) }
        func text(_ options: [String]) -> JSONValue {
            ["type": type("string"), "enum": .array(options.map(JSONValue.string))]
        }
        var fields: [String: JSONValue] = [
            "do": text(["text", "camera", "live", "length", "transition", "add_emoji", "change_emoji", "remove_emoji",
                        "add_sound", "volume", "remove_sound", "translate", "recolor", "draw", "draw_story", "look", "show", "play", "stop",
                        "undo"]),
            "scene": ["type": type("integer")],
            "move": text(["in", "out", "selection", "auto"]),
            "on": ["type": type("boolean")],
            "style": text(["crossfade", "fade-black", "push", "cut"]),
            "motion": text(["still", "pop_in", "bounce", "float_across", "spin", "fade"]),
        ]
        for name in ["text", "language", "id", "emoji", "query", "color", "prompt", "hero", "art"] {
            fields[name] = ["type": type("string")]
        }
        for name in ["keep", "missing"] { fields[name] = ["type": type("boolean")] }
        fields["scenes"] = ["type": type("array"), "items": ["type": type("object"), "properties": [
            "scene": ["type": type("integer")], "prompt": ["type": type("string")],
        ]]]
        for name in ["zoom", "seconds", "x", "y", "dx", "dy", "size", "scale", "rotation", "opacity", "volume"] {
            fields[name] = ["type": type("number")]
        }
        let edits: JSONValue = ["type": type("object"), "required": ["edits"], "properties": [
            "edits": ["type": type("array"),
                      "items": ["type": type("object"), "properties": .object(fields), "required": ["do"]]],
        ]]
        var look: [String: JSONValue] = [
            "name": .string(Self.lookTool),
            "description": "What is on screen now, what the user selected, and every scene with its text, camera, emoji and sounds.",
        ]
        var edit: [String: JSONValue] = [
            "name": .string(Self.editTool),
            "description": "Changes the story. Returns what was done and what went wrong.",
            "parameters": edits,
        ]
        if provider == .openAI {
            look["type"] = "function"
            look["parameters"] = ["type": "object", "properties": [:]]
            edit["type"] = "function"
        }
        return [.object(look), .object(edit)]
    }
}
