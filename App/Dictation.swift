import AVFoundation
import Speech

/// Turns one spoken phrase into text on this Mac, with Apple's dictation model. Nothing is sent anywhere.
@available(macOS 26.0, *)
@MainActor
final class Dictation {
    enum Failure: LocalizedError {
        case unsupportedLanguage
        case unavailable

        var errorDescription: String? {
            switch self {
            case .unsupportedLanguage: "This Mac can't recognize that language. Pick another one next to the microphone."
            case .unavailable: "Speech recognition isn't available on this Mac. You can type the request instead."
            }
        }
    }

    /// Stops by itself when the speaker has been silent this long.
    private static let pause = Duration.seconds(1.5)
    /// … or no new word came for this long: nobody speaks, or it's only noise.
    private static let patience = Duration.seconds(10)
    /// Louder than this (about −35 dB) counts as speech, not as the room.
    private static let speaking: Float = 0.3

    private let microphone = Microphone()
    private var analyzer: SpeechAnalyzer?
    private var sound: AsyncStream<AnalyzerInput>.Continuation?
    private var isCancelled = false
    /// What was heard so far, when it last changed, and when the microphone last heard a voice.
    private var text = ""
    private var changed = ContinuousClock.now
    private var spoken = ContinuousClock.now

    /// The languages dictation knows, those of this Mac's user first.
    static func languages() async -> [Locale] {
        let preferred = VoicePreferences.macLocales.map(\.language.languageCode)
        func rank(_ locale: Locale) -> Int { preferred.firstIndex(of: locale.language.languageCode) ?? preferred.count }
        func name(_ locale: Locale) -> String {
            Locale(identifier: "en").localizedString(forIdentifier: locale.identifier) ?? locale.identifier
        }
        return await DictationTranscriber.supportedLocales.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1) : name($0) < name($1)
        }
    }

    /// The first of `wanted` that dictation knows.
    static func locale(for wanted: [Locale]) async -> Locale? {
        for locale in wanted {
            if let supported = await DictationTranscriber.supportedLocale(equivalentTo: locale) { return supported }
        }
        return nil
    }

    /// Listens until a pause or `finish()` and returns the phrase. `hints` are words to expect, such as the story's names.
    func listen(in locale: Locale, hints: [String], status: (String) -> Void, onLevel: @escaping @MainActor (Float) -> Void,
                onText: (String) -> Void) async throws -> String {
        let transcriber = DictationTranscriber(locale: locale, contentHints: [.shortForm], transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults], attributeOptions: [])
        try await install(for: transcriber, locale: locale, status: status)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw Failure.unavailable
        }
        // The model stays in memory for a while, so the next request is heard without a wait.
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: .init(priority: .userInitiated, modelRetention: .lingering))
        self.analyzer = analyzer
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: format)

        let (sounds, sound) = AsyncStream<AnalyzerInput>.makeStream()
        self.sound = sound
        try await analyzer.start(inputSequence: sounds)
        guard !isCancelled else { throw CancellationError() }
        try microphone.start(format: format, onLost: { [weak self] in
            Task { @MainActor in await self?.finish() }
        }, onSound: { [weak self] buffer, level in
            sound.yield(AnalyzerInput(buffer: buffer))
            Task { @MainActor in
                onLevel(level)
                // Still speaking: the recognizer can be over a second behind the voice.
                if level > Self.speaking { self?.spoken = .now }
            }
        })
        onText("")

        changed = .now
        let watch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                let isSilent = !text.isEmpty && .now - max(changed, spoken) > Self.pause
                if isSilent || .now - changed > Self.patience { return await finish() }
            }
        }
        defer {
            watch.cancel()
            microphone.stop()
        }

        // Finished parts stay; the last part is a guess that gets better while the user speaks.
        var finished = ""
        for try await result in transcriber.results {
            let heard = finished + String(result.text.characters)
            if result.isFinal { finished = heard }
            guard heard != text else { continue }
            text = heard
            changed = .now
            onText(text)
        }
        guard !isCancelled else { throw CancellationError() }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The user is done: what was said is still recognized to the end.
    func finish() async {
        microphone.stop()
        sound?.finish()
        try? await analyzer?.finalizeAndFinishThroughEndOfInput()
    }

    /// Forgets what was said.
    func cancel() async {
        isCancelled = true
        microphone.stop()
        sound?.finish()
        await analyzer?.cancelAndFinishNow()
    }

    /// macOS downloads a language once and shares it with other apps.
    private func install(for transcriber: DictationTranscriber, locale: Locale, status: (String) -> Void) async throws {
        // An app may keep only a few languages: make room for the new one.
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(locale), reserved.count >= AssetInventory.maximumReservedLocales, let oldest = reserved.first {
            await AssetInventory.release(reservedLocale: oldest)
        }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: locale.language.languageCode?.identifier ?? "")
        status("Downloading \(name ?? "the language") for speech recognition once…")
        try await request.downloadAndInstall()
    }
}
