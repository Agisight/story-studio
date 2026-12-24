import Foundation
import XCTest
@testable import StoryEngine

final class EditAgentTests: XCTestCase {
    private func body(of request: URLRequest) throws -> JSONValue {
        try XCTUnwrap(JSONValue(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)))
    }

    // MARK: OpenAI

    /// A ChatGPT plan refuses requests with any other field, or that ask OpenAI to keep them.
    func testChatGPTRequestHasOnlyTheAllowedFields() throws {
        let request = OpenAIAgent.request("Bigger", instructions: "Rules", model: "gpt-6-luna", token: "secret")
        let body = try body(of: request)
        guard case .object(let fields) = body else { return XCTFail("not an object") }
        XCTAssertEqual(Set(fields.keys), ["model", "instructions", "input", "store", "stream", "reasoning"])
        XCTAssertEqual(body["store"], false)
        XCTAssertEqual(body["stream"], true)
        XCTAssertEqual(body["input"], [["role": "user", "content": "Bigger"]])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
    }

    func testReadsTheAnswerFromTheEventStream() throws {
        let stream = """
            event: response.created
            data: {"type":"response.created","response":{"id":"r1"}}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"{\\"say\\":"}

            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"\\"Готово\\"}"}

            event: response.completed
            data: {"type":"response.completed","response":{"id":"r1"}}

            """
        XCTAssertEqual(try OpenAIAgent.text(fromEvents: stream), #"{"say":"Готово"}"#)
    }

    func testACutOffStreamIsNotAnAnswer() {
        let stream = #"data: {"type":"response.output_text.delta","delta":"{"}"#
        XCTAssertThrowsError(try OpenAIAgent.text(fromEvents: stream))
        XCTAssertThrowsError(try OpenAIAgent.text(fromEvents: stream + "\n" + """
            data: {"type":"response.failed","response":{"error":{"code":"server_error","message":"Oops"}}}
            """)) { XCTAssertEqual($0.localizedDescription, "Oops") }
    }

    func testPlanErrorsSayWhatToDo() {
        func error(_ code: String, _ status: Int) -> AgentError {
            AgentError.read(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"m"}}"#.utf8))
        }
        XCTAssertEqual(error("subscription_sharing_usage_limit_exceeded", 429), .planLimitReached)
        XCTAssertEqual(error("subscription_sharing_user_not_eligible", 403), .planNotEligible)
        XCTAssertEqual(error("invalid_api_key", 401), .server(status: 401, message: "m"))
        XCTAssertEqual(AgentError.read(status: 500, body: Data("<html>".utf8)), .server(status: 500, message: ""))
    }

    func testOnlyVisiblePlanModelsAreOffered() {
        let data = Data("""
            {"models":[{"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},
                       {"slug":"internal","display_name":"Internal","visibility":"hide"}]}
            """.utf8)
        XCTAssertEqual(OpenAIAgent.planModels(from: data).map(\.id), ["gpt-6.2-sol"])
    }

    // MARK: Gemini

    func testGeminiKeyIsNotInTheAddress() throws {
        let request = GeminiAgent.request("Bigger", instructions: "Rules", model: "gemini-3.5-flash-lite", apiKey: "secret")
        XCTAssertEqual(request.url?.absoluteString,
                       "https://generativelanguage.googleapis.com/v1beta/models/gemini-3.5-flash-lite:generateContent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "secret")
        XCTAssertEqual(try body(of: request)["generationConfig"]?["responseMimeType"], "application/json")
    }

    func testReadsGeminiAnswersWithoutTheThoughts() throws {
        let data = Data("""
            {"candidates":[{"content":{"role":"model","parts":[{"text":"hm","thought":true},{"text":"{}"}]},"finishReason":"STOP"}]}
            """.utf8)
        XCTAssertEqual(try GeminiAgent.text(from: data), "{}")
        XCTAssertThrowsError(try GeminiAgent.text(from: Data(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#.utf8)))
    }

    // MARK: Any agent

    private final class ScriptedAgent: EditAgent, @unchecked Sendable {
        var answers: [String]
        var requests: [String] = []
        init(_ answers: [String]) { self.answers = answers }
        func answer(_ request: String, instructions: String) async throws -> String {
            requests.append(request)
            return answers.removeFirst()
        }
    }

    private var context: EditContext {
        let project = StoryProject(title: "T", folderURL: URL(fileURLWithPath: "/tmp"), scenes: [
            StoryScene(imageURL: URL(fileURLWithPath: "/tmp/a.png"), text: "A fox."),
        ])
        return EditContext(project: project, timeline: Timeline(project: project, settings: RenderSettings()), time: 0,
                           format: .landscape16x9, language: "en", names: EmojiNames())
    }

    func testAnUnreadableAnswerIsAskedForOnceMore() async throws {
        let agent = ScriptedAgent(["I will do it!", #"{"say":"Done","edits":[{"do":"play"}]}"#])
        let plan = try await agent.plan(for: "play it", context: context)
        XCTAssertEqual(plan.commands, [.play])
        XCTAssertEqual(agent.requests.count, 2)
        XCTAssertTrue(agent.requests[0].contains("The user says: play it"))
    }

    func testAGoodAnswerIsAskedForOnce() async throws {
        let agent = ScriptedAgent([#"{"say":"Which one?","edits":[]}"#])
        let plan = try await agent.plan(for: "change it", context: context)
        XCTAssertEqual(plan, EditPlan(say: "Which one?"))
    }
}
