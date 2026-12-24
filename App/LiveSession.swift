import AVFoundation
import StoryEngine

/// One live conversation: sends the microphone to the provider, plays the agent's voice and has its calls carried out.
/// The microphone rests while the agent speaks, so it doesn't hear itself from the Mac's speakers.
@MainActor
final class LiveSession {
    enum Failure: LocalizedError {
        case keyRefused
        case ended(String)

        var errorDescription: String? {
            switch self {
            case .keyRefused: "The API key wasn’t accepted. Check it in Settings → Voice."
            case .ended(let reason): "The conversation ended: \(reason)"
            }
        }
    }

    private let conversation: LiveConversation
    private let microphone = Microphone()
    private let player = SpeechPlayer()
    private var socket: URLSessionWebSocketTask?
    private var sender: Task<Void, Never>?
    private var isMicrophoneSent = false
    /// The server is still sending an answer.
    private var isAnswering = false
    /// The user has heard enough of this answer: the rest of it isn't played.
    private var isAnswerStopped = false

    /// What happens, for the screen.
    var onEvent: (LiveEvent) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }
    /// Carries out the agent's calls and returns their results.
    var onCall: (LiveCall) async -> JSONValue = { _ in .null }

    init(conversation: LiveConversation) {
        self.conversation = conversation
    }

    var isSpeaking: Bool { player.isSpeaking }

    /// Talks until the task is cancelled or the server ends the conversation; then throws why.
    func run(apiKey: String, story: String) async throws {
        try await Microphone.requestAccess()
        let socket = URLSession.shared.webSocketTask(with: conversation.connection(apiKey: apiKey))
        socket.maximumMessageSize = 16 * 1_048_576
        self.socket = socket
        socket.resume()
        defer { close() }
        try await withTaskCancellationHandler {
            do {
                try await send(conversation.setup(story: story))
                while true {
                    let text = switch try await socket.receive() {
                    case .string(let text): text
                    case .data(let data): String(decoding: data, as: UTF8.self)
                    @unknown default: ""
                    }
                    for event in conversation.events(from: text) {
                        // What was on its way when the user hung up must not do anything any more.
                        try Task.checkCancellation()
                        try await handle(event)
                    }
                }
            } catch {
                try Task.checkCancellation()
                throw Self.reason(for: error, socket: socket)
            }
        } onCancel: {
            socket.cancel(with: .normalClosure, reason: nil)
        }
    }

    /// Something typed instead of spoken.
    func type(_ text: String) async throws {
        stopSpeaking()
        for message in conversation.typed(text) { try await send(message) }
    }

    /// The user has heard enough of this answer.
    func stopSpeaking() {
        guard isAnswering || player.isSpeaking else { return }
        player.stop()
        isAnswerStopped = isAnswering
        if isAnswering, let message = conversation.cancelAnswer { Task { try? await send(message) } }
    }

    private func handle(_ event: LiveEvent) async throws {
        switch event {
        case .ready:
            try startMicrophone()
        case .voice(let sound):
            isAnswering = true
            if !isAnswerStopped { try player.play(sound) }
        case .interrupted:
            player.stop()
            answerEnded()
        case .turnEnded:
            answerEnded()
        case .calls(let calls):
            var results: [(call: LiveCall, result: JSONValue)] = []
            for call in calls { results.append((call, await onCall(call))) }
            for message in conversation.results(results) { try await send(message) }
        default:
            break
        }
        onEvent(event)
    }

    private func answerEnded() {
        isAnswering = false
        isAnswerStopped = false
    }

    private func startMicrophone() throws {
        guard sender == nil, let format = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                                        sampleRate: conversation.provider.microphoneRate,
                                                        channels: 1, interleaved: true) else { return }
        // About four seconds: on a slow connection old sound is dropped instead of arriving late.
        let (sounds, sound) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(40))
        try microphone.start(format: format, onLost: { [weak self] in
            Task { @MainActor in self?.restartMicrophone() }
        }, onSound: { [weak self] buffer, level in
            sound.yield(buffer.pcm16)
            Task { @MainActor in self?.onLevel(level) }
        })
        sender = Task { [weak self] in
            // One after another, so the pieces arrive in order.
            for await pcm in sounds { await self?.sendMicrophone(pcm) }
        }
    }

    private func sendMicrophone(_ pcm: Data) async {
        if player.isSpeaking {
            if isMicrophoneSent, let message = conversation.microphonePaused { try? await send(message) }
            isMicrophoneSent = false
        } else {
            isMicrophoneSent = true
            try? await send(conversation.microphone(pcm))
        }
    }

    /// Headphones were plugged in or out: go on with the new microphone.
    private func restartMicrophone() {
        guard socket != nil else { return }
        microphone.stop()
        sender?.cancel()
        sender = nil
        do {
            try startMicrophone()
        } catch {
            onEvent(.problem(error.localizedDescription))
        }
    }

    private func send(_ message: JSONValue) async throws {
        try await socket?.send(.string(message.description))
    }

    private func close() {
        microphone.stop()
        player.stop()
        sender?.cancel()
        sender = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }

    /// The server's own words, when it gave a reason.
    private static func reason(for error: Error, socket: URLSessionWebSocketTask) -> Error {
        if let status = (socket.response as? HTTPURLResponse)?.statusCode, status == 401 || status == 403 {
            return Failure.keyRefused
        }
        if let reason = socket.closeReason.map({ String(decoding: $0, as: UTF8.self) }), !reason.isEmpty {
            return Failure.ended(reason)
        }
        return error is URLError ? Failure.ended(error.localizedDescription) : error
    }
}
