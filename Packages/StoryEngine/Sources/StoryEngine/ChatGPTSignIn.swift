import CryptoKit
import Foundation

/// The signed-in ChatGPT account: tokens for the user's own plan. Kept in the Keychain only.
public struct ChatGPTTokens: Codable, Equatable, Sendable {
    /// The id OpenAI gave this copy of the app at the first sign-in.
    public var clientID: String
    public var access: String
    public var refresh: String
    public var expires: Date
    /// The account's email or name, to show who is signed in.
    public var account: String?

    /// An access token lives for an hour; it's renewed a little earlier, so a request never starts with a dying one.
    public var needsRefresh: Bool { expires.timeIntervalSinceNow < 60 }
}

/// "Sign in with ChatGPT" for open-source and personal apps: the user's ChatGPT plan pays for the requests.
/// OAuth with PKCE: the browser shows OpenAI's page and returns the answer to a port on this Mac.
/// https://developers.openai.com/siwc
public enum ChatGPTSignIn {
    static let issuer = "https://auth.openai.com"
    static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    static let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    static let resource = "https://api.openai.com/v1"
    /// Without it the plan doesn't pay for requests.
    static let planScope = "chatgpt.tokens.use.direct"
    static let scope = "openid profile email offline_access resource.invoke \(planScope)"
    /// Asks OpenAI to register this copy of the app; the answer brings its own id.
    static let newClient = "dynamic_agent_client"
    static let callbackPath = "/auth/callback"

    public enum Failure: LocalizedError, Equatable {
        case refused
        case planNotShared
        case badAnswer
        case server(String)

        public var errorDescription: String? {
            switch self {
            case .refused: "The sign-in was cancelled in the browser."
            case .planNotShared: "ChatGPT didn't allow using your plan here. Sign in again and allow it."
            case .badAnswer: "The sign-in answer couldn't be verified. Try again."
            case .server(let message): "ChatGPT sign-in failed: \(message)"
            }
        }
    }

    /// One try to sign in: the secrets sent with it have to match what comes back.
    public struct Attempt: Sendable {
        let clientID: String?
        let hostID: String
        let port: UInt16
        let state = ChatGPTSignIn.random()
        let nonce = ChatGPTSignIn.random()
        let verifier = ChatGPTSignIn.random()

        /// `hostID` names this Mac ("urn:uuid:…") and stays the same between sign-ins; `clientID` is nil the first time.
        public init(clientID: String?, hostID: String, port: UInt16) {
            self.clientID = clientID
            self.hostID = hostID
            self.port = port
        }

        var redirectURI: String { "http://127.0.0.1:\(port)\(ChatGPTSignIn.callbackPath)" }

        /// OpenAI's page to open in the browser.
        public var url: URL {
            var fields = [
                "client_id": clientID ?? ChatGPTSignIn.newClient,
                "ext_agent_host_id": hostID,
                "response_type": "code",
                "redirect_uri": redirectURI,
                "scope": ChatGPTSignIn.scope,
                "resource": ChatGPTSignIn.resource,
                "state": state,
                "nonce": nonce,
                "code_challenge": ChatGPTSignIn.challenge(for: verifier),
                "code_challenge_method": "S256",
            ]
            if clientID == nil { fields["agent_name_hint"] = "Story Studio" }
            return URL(string: "\(ChatGPTSignIn.authorizeURL)?\(ChatGPTSignIn.form(fields))")!
        }

        /// What the browser brought back to the port on this Mac.
        public enum Callback: Equatable, Sendable {
            case code(String, clientID: String)
            case refused
            /// Not the answer to this attempt (a favicon, another page or program): keep waiting.
            case unrelated
        }

        /// Reads the head of the browser's HTTP request.
        public func callback(from request: String) -> Callback {
            let lines = request.components(separatedBy: "\r\n")
            let parts = lines[0].split(separator: " ")
            let host = lines.dropFirst().first { $0.lowercased().hasPrefix("host:") }?
                .dropFirst("host:".count).trimmingCharacters(in: .whitespaces)
            // Another website could point its own name at 127.0.0.1; the Host header gives it away.
            guard parts.count >= 2, parts[0] == "GET", host == "127.0.0.1:\(port)",
                  let address = URLComponents(string: String(parts[1])), address.path == ChatGPTSignIn.callbackPath
            else { return .unrelated }
            let fields = Dictionary((address.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            guard fields["state"] == state else { return .unrelated }
            guard let code = fields["code"], !code.isEmpty else { return .refused }
            let client = fields["client_id"] ?? clientID ?? ""
            guard client != ChatGPTSignIn.newClient, client.wholeMatch(of: #/[A-Za-z0-9_\-]{1,200}/#) != nil else { return .refused }
            return .code(code, clientID: client)
        }

        /// Trades the code for tokens and checks that they are for this app and this attempt.
        public func tokens(code: String, clientID: String, session: URLSession = .shared) async throws -> ChatGPTTokens {
            let answer = try await ChatGPTSignIn.post(ChatGPTSignIn.tokenURL, [
                "grant_type": "authorization_code",
                "client_id": clientID,
                "code": code,
                "code_verifier": verifier,
                "redirect_uri": redirectURI,
                "resource": ChatGPTSignIn.resource,
            ], session: session)
            return try tokens(from: answer, clientID: clientID, now: Date())
        }

        func tokens(from answer: JSONValue, clientID: String, now: Date) throws -> ChatGPTTokens {
            guard let access = answer["access_token"]?.string, let refresh = answer["refresh_token"]?.string,
                  let claims = answer["id_token"]?.string.flatMap(ChatGPTSignIn.claims),
                  claims["iss"]?.string == ChatGPTSignIn.issuer,
                  claims["aud"]?.string == clientID || claims["aud"]?.array?.contains(.string(clientID)) == true,
                  claims["nonce"]?.string == nonce,
                  let expires = claims["exp"]?.double, expires > now.timeIntervalSince1970
            else { throw Failure.badAnswer }
            guard answer["scope"]?.string?.split(separator: " ").contains(Substring(ChatGPTSignIn.planScope)) == true
            else { throw Failure.planNotShared }
            return ChatGPTTokens(clientID: clientID, access: access, refresh: refresh,
                                 expires: now.addingTimeInterval(answer["expires_in"]?.double ?? 3600),
                                 account: claims["email"]?.string ?? claims["name"]?.string)
        }
    }

    /// New tokens for the old ones. A refresh token works once, so the caller must store the result and never
    /// refresh twice at the same time. Throws `AgentError.needsSignIn` when the user has to sign in again.
    public static func refresh(_ tokens: ChatGPTTokens, session: URLSession = .shared) async throws -> ChatGPTTokens {
        let answer = try await post(tokenURL, [
            "grant_type": "refresh_token",
            "client_id": tokens.clientID,
            "refresh_token": tokens.refresh,
            "resource": resource,
        ], session: session)
        guard let access = answer["access_token"]?.string else { throw Failure.badAnswer }
        var renewed = tokens
        renewed.access = access
        renewed.refresh = answer["refresh_token"]?.string ?? tokens.refresh
        renewed.expires = Date().addingTimeInterval(answer["expires_in"]?.double ?? 3600)
        return renewed
    }

    /// Tells OpenAI to forget the sign-in.
    public static func revoke(_ tokens: ChatGPTTokens, session: URLSession = .shared) async {
        let discovery = URL(string: "\(issuer)/.well-known/openid-configuration")!
        guard let (data, _) = try? await session.data(from: discovery),
              let address = JSONValue(String(decoding: data, as: UTF8.self))?["revocation_endpoint"]?.string,
              let url = URL(string: address), url.scheme == "https", url.host == "auth.openai.com" else { return }
        _ = try? await post(url, ["token": tokens.refresh, "token_type_hint": "refresh_token",
                                  "client_id": tokens.clientID], session: session)
    }

    // MARK: Requests

    private static func post(_ url: URL, _ fields: [String: String], session: URLSession) async throws -> JSONValue {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(form(fields).utf8)
        let (data, response) = try await session.data(for: request)
        let answer = JSONValue(String(decoding: data, as: UTF8.self))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else { throw failure(status: status, answer: answer) }
        return answer ?? .null
    }

    /// OAuth servers send `{"error": "invalid_grant", "error_description": …}`, OpenAI also `{"error": {"code": …}}`.
    static func failure(status: Int, answer: JSONValue?) -> Error {
        let error = answer?["error"]
        let code = error?["code"]?.string ?? error?.string ?? ""
        let signInAgain = ["invalid_grant", "invalid_client", "refresh_token_expired", "refresh_token_reused",
                           "refresh_token_invalidated"]
        if signInAgain.contains(code) { return AgentError.needsSignIn }
        return Failure.server(error?["message"]?.string ?? answer?["error_description"]?.string
                              ?? (code.isEmpty ? "error \(status)" : code))
    }

    static func form(_ fields: [String: String]) -> String {
        // Only these characters are safe both in an address and in a form body.
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&")
    }

    // MARK: Secrets

    /// 256 random bits. `SystemRandomNumberGenerator` is cryptographically secure on Apple platforms.
    static func random() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// The readable part of an ID token. Its signature needn't be checked: the token comes straight from
    /// OpenAI's server over TLS (OpenID Connect Core, 3.1.3.7).
    static func claims(of token: String) -> JSONValue? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        return Data(base64Encoded: payload).flatMap { JSONValue(String(decoding: $0, as: UTF8.self)) }
    }
}
