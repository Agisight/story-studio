import Foundation
import XCTest
@testable import StoryEngine

final class LiveVoiceTests: XCTestCase {
    private let openAI = LiveConversation(provider: .openAI, model: "gpt-realtime-2.1")
    private let gemini = LiveConversation(provider: .gemini, model: "gemini-3.8-live")

    func testConnections() {
        let request = openAI.connection(apiKey: "secret")
        XCTAssertEqual(request.url?.absoluteString, "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        XCTAssertEqual(gemini.connection(apiKey: "a+b").url?.scheme, "wss")
    }

    func testSetupTellsTheStoryAndTheTools() {
        let session = openAI.setup(story: "1. A fox.")["session"]
        XCTAssertEqual(session?["instructions"]?.string?.hasSuffix("1. A fox."), true)
        XCTAssertEqual(session?["tools"]?.array?.compactMap { $0["name"]?.string }, ["look_at_story", "edit_story"])
        XCTAssertEqual(session?["audio"]?["input"]?["format"], ["type": "audio/pcm", "rate": 24_000])

        let setup = gemini.setup(story: "")["setup"]
        XCTAssertEqual(setup?["model"], "models/gemini-3.8-live")
        let declarations = setup?["tools"]?.array?.first?["functionDeclarations"]?.array
        XCTAssertEqual(declarations?.last?["parameters"]?["type"], "OBJECT")
        XCTAssertEqual(setup?["inputAudioTranscription"]?.description, "{}")
    }

    /// The schema's words have to be ones the app understands.
    func testEveryEditInTheSchemaIsUnderstood() throws {
        let tool = openAI.setup(story: "")["session"]?["tools"]?.array?.last
        let fields = tool?["parameters"]?["properties"]?["edits"]?["items"]?["properties"]
        let names = try XCTUnwrap(fields?["do"]?["enum"]?.array?.compactMap(\.string))
        for name in names {
            let edit: JSONValue = ["do": .string(name), "scene": 1, "text": "a", "move": "in", "style": "cut", "query": "rain",
                                   "volume": 1, "language": "de", "emoji": "🦊", "color": "red", "prompt": "a fox in the snow"]
            XCTAssertNotNil(EditCommand(edit), name)
        }
        for motion in try XCTUnwrap(fields?["motion"]?["enum"]?.array?.compactMap(\.string)) {
            XCTAssertNotNil(StickerPreset(spoken: motion), motion)
        }
    }

    func testOpenAIEvents() {
        XCTAssertEqual(openAI.events(from: #"{"type":"session.created"}"#), [])
        XCTAssertEqual(openAI.events(from: #"{"type":"session.updated"}"#), [.ready])
        XCTAssertEqual(openAI.events(from: #"{"type":"response.output_audio.delta","delta":"AAE="}"#), [.voice(Data([0, 1]))])
        XCTAssertEqual(openAI.events(from: """
            {"type":"conversation.item.input_audio_transcription.completed","transcript":"сделай крупнее"}
            """), [.heard("сделай крупнее", isWhole: true)])
        XCTAssertEqual(openAI.events(from: #"{"type":"response.done","response":{"status":"completed","output":[]}}"#), [.turnEnded])
        XCTAssertEqual(openAI.events(from: """
            {"type":"response.done","response":{"status":"completed","output":[{"type":"function_call","call_id":"c1",
             "name":"edit_story","arguments":"{\\"edits\\":[{\\"do\\":\\"play\\"}]}"}]}}
            """), [.calls([LiveCall(id: "c1", name: "edit_story", arguments: ["edits": [["do": "play"]]])])])
        // An answer the user stopped may hold half a call.
        XCTAssertEqual(openAI.events(from: """
            {"type":"response.done","response":{"status":"cancelled","output":[{"type":"function_call","call_id":"c1",
             "name":"edit_story","arguments":"{\\"edits\\":[{"}]}}
            """), [.turnEnded])
        XCTAssertEqual(openAI.events(from: #"{"type":"error","error":{"code":"response_cancel_not_active","message":"x"}}"#), [])
        XCTAssertEqual(openAI.events(from: #"{"type":"error","error":{"message":"No credits"}}"#), [.problem("No credits")])
    }

    func testGeminiEvents() {
        XCTAssertEqual(gemini.events(from: #"{"setupComplete":{}}"#), [.ready])
        XCTAssertEqual(gemini.events(from: """
            {"serverContent":{"outputTranscription":{"text":"Готово"},
             "modelTurn":{"parts":[{"inlineData":{"mimeType":"audio/pcm;rate=24000","data":"AAE="}}]}}}
            """), [.said("Готово"), .voice(Data([0, 1]))])
        XCTAssertEqual(gemini.events(from: #"{"serverContent":{"interrupted":true,"turnComplete":true}}"#), [.interrupted, .turnEnded])
        XCTAssertEqual(gemini.events(from: """
            {"toolCall":{"functionCalls":[{"id":"1","name":"look_at_story","args":{}}]}}
            """), [.calls([LiveCall(id: "1", name: "look_at_story", arguments: [:])])])
        XCTAssertEqual(gemini.events(from: #"{"goAway":{"timeLeft":"10s"}}"#), [.ending])
    }

    func testResultsGoBackToTheCallTheyBelongTo() {
        let call = LiveCall(id: "c1", name: "edit_story", arguments: .null)
        let result: JSONValue = ["done": ["Scene 1: text"]]
        let toOpenAI = openAI.results([(call, result)])
        XCTAssertEqual(toOpenAI.count, 2)
        XCTAssertEqual(toOpenAI[0]["item"], ["type": "function_call_output", "call_id": "c1",
                                             "output": #"{"done":["Scene 1: text"]}"#])
        XCTAssertEqual(toOpenAI[1], ["type": "response.create"])
        XCTAssertEqual(gemini.results([(call, result)]), [["toolResponse": ["functionResponses": [
            ["id": "c1", "name": "edit_story", "response": result],
        ]]]])
    }
}
