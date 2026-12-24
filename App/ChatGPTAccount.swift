import AppKit
import Network
import Observation
import StoryEngine

/// The user's ChatGPT account for voice edits: signs in through the browser and keeps the tokens in the Keychain.
@MainActor
@Observable
final class ChatGPTAccount {
    private(set) var isSignedIn: Bool { didSet { defaults.set(isSignedIn, forKey: "chatgpt.signedIn") } }
    /// The signed-in e-mail, once the Keychain was read.
    private(set) var name: String?
    private(set) var isSigningIn = false
    /// The plan's models, for the picker in Settings.
    private(set) var models: [OpenAIAgent.PlanModel] = []
    var errorMessage: String?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var tokens: ChatGPTTokens?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var renewal: Task<ChatGPTTokens, Error>?
    private static let keychainAccount = "chatgpt-tokens"

    init() {
        isSignedIn = defaults.bool(forKey: "chatgpt.signedIn")
    }

    /// Names this Mac to OpenAI, so signing in again continues the same connection. It says nothing about the user.
    private var hostID: String {
        if let saved = defaults.string(forKey: "chatgpt.hostID") { return saved }
        let id = "urn:uuid:\(UUID().uuidString.lowercased())"
        defaults.set(id, forKey: "chatgpt.hostID")
        return id
    }

    func signIn() {
        guard !isSigningIn else { return }
        isSigningIn = true
        errorMessage = nil
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let listener = SignInListener()
                defer { listener.stop() }
                let port = try await listener.start()
                let attempt = ChatGPTSignIn.Attempt(clientID: defaults.string(forKey: "chatgpt.clientID"),
                                                    hostID: hostID, port: port)
                NSWorkspace.shared.open(attempt.url)
                let answer = try await listener.answer(to: attempt)
                NSApp.activate()
                guard case .code(let code, let clientID) = answer else { throw ChatGPTSignIn.Failure.refused }
                let tokens = try await attempt.tokens(code: code, clientID: clientID)
                defaults.set(clientID, forKey: "chatgpt.clientID")
                store(tokens)
                await loadModels()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func signOut() {
        if let tokens = tokens ?? Self.saved() {
            Task { await ChatGPTSignIn.revoke(tokens) }
        }
        forget()
    }

    /// Reads who is signed in and which models the plan has. Call before showing them.
    func load() async {
        guard isSignedIn else { return }
        if tokens == nil { tokens = Self.saved() }
        name = tokens?.account
        guard tokens != nil else { return forget() }
        if models.isEmpty { await loadModels() }
    }

    private func loadModels() async {
        do {
            models = try await OpenAIAgent.planModels(token: try await token())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// The model to use: the picked one while the plan has it, else the plan's first.
    func model(preferred: String) async throws -> String {
        if models.isEmpty { models = try await OpenAIAgent.planModels(token: try await token()) }
        guard let first = models.first else { throw AgentError.planNotEligible }
        return models.contains { $0.id == preferred } ? preferred : first.id
    }

    /// A valid access token. A refresh token works only once, so all callers share one renewal.
    func token(renew: Bool = false) async throws -> String {
        guard isSignedIn, let current = tokens ?? Self.saved() else { throw AgentError.needsSignIn }
        tokens = current
        guard renew || current.needsRefresh else { return current.access }
        let task = renewal ?? Task { try await ChatGPTSignIn.refresh(current) }
        renewal = task
        defer { renewal = nil }
        do {
            let renewed = try await task.value
            if renewed != tokens { store(renewed) }
            return renewed.access
        } catch AgentError.needsSignIn {
            forget()
            throw AgentError.needsSignIn
        }
    }

    private func store(_ tokens: ChatGPTTokens) {
        self.tokens = tokens
        name = tokens.account
        isSignedIn = true
        if let data = try? JSONEncoder().encode(tokens) {
            Keychain.set(String(decoding: data, as: UTF8.self), account: Self.keychainAccount)
        }
    }

    private func forget() {
        tokens = nil
        name = nil
        models = []
        isSignedIn = false
        Keychain.set("", account: Self.keychainAccount)
    }

    private static func saved() -> ChatGPTTokens? {
        Keychain.get(account: keychainAccount).flatMap { try? JSONDecoder().decode(ChatGPTTokens.self, from: Data($0.utf8)) }
    }
}

/// Waits on 127.0.0.1 for the browser to come back from the sign-in page. Other computers can't reach it.
private final class SignInListener: @unchecked Sendable {
    private let queue = DispatchQueue(label: "StoryStudio.sign-in")
    private var listener: NWListener?
    // Used on `queue` only.
    private var attempt: ChatGPTSignIn.Attempt?
    private var answered: CheckedContinuation<ChatGPTSignIn.Attempt.Callback, Error>?

    /// Opens a free port and returns its number.
    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        return try await withCheckedThrowingContinuation { continuation in
            var waiting: CheckedContinuation<UInt16, Error>? = continuation
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    waiting?.resume(returning: listener.port?.rawValue ?? 0)
                    waiting = nil
                case .failed(let error):
                    waiting?.resume(throwing: error)
                    waiting = nil
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    /// The browser's answer to this attempt; everything else that knocks on the port is ignored.
    func answer(to attempt: ChatGPTSignIn.Attempt) async throws -> ChatGPTSignIn.Attempt.Callback {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.attempt = attempt
                    self.answered = continuation
                }
                // The sign-in page itself expires; don't keep the port open forever.
                queue.asyncAfter(deadline: .now() + 600) { self.finish(.failure(ChatGPTSignIn.Failure.refused)) }
            }
        } onCancel: {
            queue.async { self.finish(.failure(CancellationError())) }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func finish(_ result: Result<ChatGPTSignIn.Attempt.Callback, Error>) {
        answered?.resume(with: result)
        answered = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(from: connection, head: Data())
    }

    private func receive(from connection: NWConnection, head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            let head = head + (data ?? Data())
            let request = String(decoding: head, as: UTF8.self)
            guard request.contains("\r\n\r\n") else {
                guard !isComplete, error == nil, head.count < 65_536 else { return connection.cancel() }
                return self.receive(from: connection, head: head)
            }
            let callback = self.attempt?.callback(from: request) ?? .unrelated
            self.reply(to: connection, callback)
            if callback != .unrelated { self.finish(.success(callback)) }
        }
    }

    private func reply(to connection: NWConnection, _ callback: ChatGPTSignIn.Attempt.Callback) {
        let (status, text) = switch callback {
        case .code: ("200 OK", "You are signed in. Go back to Story Studio.")
        case .refused: ("200 OK", "The sign-in was cancelled. You can close this page.")
        case .unrelated: ("400 Bad Request", "This page belongs to a Story Studio sign-in.")
        }
        let page = """
            <!doctype html><meta charset="utf-8"><title>Story Studio</title>\
            <body style="font: 18px -apple-system; text-align: center; margin-top: 20vh">\(text)</body>
            """
        let answer = """
            HTTP/1.1 \(status)\r
            Content-Type: text/html; charset=utf-8\r
            Content-Length: \(page.utf8.count)\r
            Cache-Control: no-store\r
            Referrer-Policy: no-referrer\r
            Connection: close\r
            \r
            \(page)
            """
        connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
