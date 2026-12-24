import Foundation
import XCTest
@testable import StoryEngine

final class ChatGPTSignInTests: XCTestCase {
    private let attempt = ChatGPTSignIn.Attempt(clientID: nil, hostID: "urn:uuid:1", port: 50123)

    private func browserRequest(_ query: String, host: String = "127.0.0.1:50123", path: String = "/auth/callback") -> String {
        "GET \(path)?\(query) HTTP/1.1\r\nHost: \(host)\r\nAccept: text/html\r\n\r\n"
    }

    /// The example from RFC 7636, appendix B.
    func testChallengeMatchesTheStandard() {
        XCTAssertEqual(ChatGPTSignIn.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testSignInPageAddress() throws {
        let fields = try XCTUnwrap(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false)?.queryItems)
        let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(query["client_id"], "dynamic_agent_client")
        XCTAssertEqual(query["agent_name_hint"], "Story Studio")
        XCTAssertEqual(query["redirect_uri"], "http://127.0.0.1:50123/auth/callback")
        XCTAssertEqual(query["scope"]?.contains("chatgpt.tokens.use.direct"), true)
        XCTAssertEqual(query["code_challenge"], ChatGPTSignIn.challenge(for: attempt.verifier))
        XCTAssertFalse(attempt.url.absoluteString.contains(attempt.verifier), "the verifier stays on this Mac")
        XCTAssertFalse(attempt.url.absoluteString.contains("+"))

        let again = ChatGPTSignIn.Attempt(clientID: "oaiapp_1", hostID: "urn:uuid:1", port: 1)
        XCTAssertTrue(again.url.absoluteString.contains("client_id=oaiapp_1"))
        XCTAssertFalse(again.url.absoluteString.contains("agent_name_hint"))
        XCTAssertNotEqual(again.state, attempt.state)
    }

    func testReadsTheCodeFromTheBrowser() {
        XCTAssertEqual(attempt.callback(from: browserRequest("code=abc&state=\(attempt.state)&client_id=oaiapp_7")),
                       .code("abc", clientID: "oaiapp_7"))
        XCTAssertEqual(attempt.callback(from: browserRequest("error=access_denied&state=\(attempt.state)")), .refused)
    }

    func testOtherRequestsAreIgnored() {
        let good = "code=abc&state=\(attempt.state)&client_id=oaiapp_7"
        XCTAssertEqual(attempt.callback(from: browserRequest("code=abc&state=wrong&client_id=oaiapp_7")), .unrelated)
        XCTAssertEqual(attempt.callback(from: browserRequest(good, host: "evil.example:50123")), .unrelated)
        XCTAssertEqual(attempt.callback(from: browserRequest(good, path: "/favicon.ico")), .unrelated)
        XCTAssertEqual(attempt.callback(from: ""), .unrelated)
        XCTAssertEqual(attempt.callback(from: browserRequest("code=abc&state=\(attempt.state)&client_id=a%20b")), .refused)
    }

    private func idToken(_ claims: JSONValue) -> JSONValue {
        .string("e30." + ChatGPTSignIn.base64URL(Data(claims.description.utf8)) + ".sig")
    }

    private func answer(nonce: String, client: String = "oaiapp_7", exp: Double = 2_000,
                        scope: String = "openid chatgpt.tokens.use.direct") -> JSONValue {
        ["access_token": "a", "refresh_token": "r", "expires_in": 3600, "scope": .string(scope),
         "id_token": idToken(["iss": "https://auth.openai.com", "aud": [.string(client)], "exp": .number(exp),
                              "nonce": .string(nonce), "email": "me@example.com"])]
    }

    func testTokensAreForThisAppAndThisAttempt() throws {
        let now = Date(timeIntervalSince1970: 1_000)
        let tokens = try attempt.tokens(from: answer(nonce: attempt.nonce), clientID: "oaiapp_7", now: now)
        XCTAssertEqual(tokens, ChatGPTTokens(clientID: "oaiapp_7", access: "a", refresh: "r",
                                             expires: Date(timeIntervalSince1970: 4_600), account: "me@example.com"))
        for bad in [answer(nonce: "other"), answer(nonce: attempt.nonce, client: "another"),
                    answer(nonce: attempt.nonce, exp: 500)] {
            XCTAssertThrowsError(try attempt.tokens(from: bad, clientID: "oaiapp_7", now: now)) {
                XCTAssertEqual($0 as? ChatGPTSignIn.Failure, .badAnswer)
            }
        }
        XCTAssertThrowsError(try attempt.tokens(from: answer(nonce: attempt.nonce, scope: "openid"), clientID: "oaiapp_7", now: now)) {
            XCTAssertEqual($0 as? ChatGPTSignIn.Failure, .planNotShared)
        }
    }

    func testAnOldSignInAsksToSignInAgain() {
        XCTAssertEqual(ChatGPTSignIn.failure(status: 400, answer: ["error": "invalid_grant"]) as? AgentError, .needsSignIn)
        XCTAssertEqual(ChatGPTSignIn.failure(status: 401, answer: ["error": ["code": "refresh_token_reused"]]) as? AgentError,
                       .needsSignIn)
        XCTAssertEqual(ChatGPTSignIn.failure(status: 500, answer: nil) as? ChatGPTSignIn.Failure, .server("error 500"))
    }
}
