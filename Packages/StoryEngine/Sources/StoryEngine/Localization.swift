import AVFoundation
import Foundation
import NaturalLanguage
import Translation

/// A language the story can be exported in.
public struct StoryLanguage: Identifiable, Hashable, Sendable {
    /// Language code: "en", "de", "zh-Hans".
    public let code: String

    public init(code: String) {
        self.code = code
    }

    public var id: String { code }
    /// "German", "Japanese": the UI is in English.
    public var name: String { Locale(identifier: "en").localizedString(forIdentifier: code) ?? code }

    /// A language the way an agent or a person names it: "de", "German", "немецкий", "zh".
    public init?(spoken name: String) {
        let word = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let english = Locale(identifier: "en"), local = Locale.current
        let match = Self.common.first { language in
            language.code.lowercased() == word || language.name.lowercased() == word
                || local.localizedString(forIdentifier: language.code)?.lowercased() == word
        } ?? Self.common.first {
            // "de-DE" is German; "zh" alone is the simplified Chinese on the list.
            $0.code.lowercased().split(separator: "-")[0] == word.split(separator: "-").first ?? ""
        }
        if let match {
            self = match
        } else if (2...3).contains(word.count), english.localizedString(forLanguageCode: word) != nil {
            self.init(code: word)
        } else {
            return nil
        }
    }

    /// Languages offered in the app; Apple Translate and the system voices cover all of them.
    public static let common: [StoryLanguage] = [
        "en", "ru", "de", "fr", "es", "it", "pt", "ja", "ko", "zh-Hans", "ar", "hi", "tr", "uk",
    ].map(StoryLanguage.init)
}

public enum LocalizationError: LocalizedError {
    case needsNewerMacOS
    case languagesNotInstalled(from: String, to: String)
    case unsupported(from: String, to: String)

    public var errorDescription: String? {
        switch self {
        case .needsNewerMacOS:
            "Translating inside the app needs macOS 26."
        case .languagesNotInstalled(let from, let to):
            """
            \(StoryLanguage(code: from).name) → \(StoryLanguage(code: to).name) isn't downloaded yet. \
            Add both in System Settings → General → Language & Region → Translation Languages, then translate again.
            """
        case .unsupported(let from, let to):
            "Apple Translate can't translate \(StoryLanguage(code: from).name) into \(StoryLanguage(code: to).name)."
        }
    }
}

/// Subtitles and narration in other languages, on device: Apple Translate for the text,
/// system voices for the narration.
public enum StoryLocalizer {
    /// The language the story is written in, read from all its scene texts.
    public static func sourceLanguage(of project: StoryProject) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(project.scenes.map(\.text).joined(separator: "\n"))
        return recognizer.dominantLanguage?.rawValue ?? "en"
    }

    /// Fills in the missing translations into `target` (existing ones, maybe edited by hand, are kept).
    public static func translate(_ project: StoryProject, to target: String,
                                 progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> StoryProject {
        let source = sourceLanguage(of: project)
        var project = project
        guard target != source else { return project }
        let missing = project.scenes.indices.filter {
            !project.scenes[$0].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && project.scenes[$0].translations[target] == nil
        }
        guard !missing.isEmpty else { return project }
        guard #available(macOS 26.0, *) else { throw LocalizationError.needsNewerMacOS }

        let from = Locale.Language(identifier: source)
        let to = Locale.Language(identifier: target)
        switch await LanguageAvailability().status(from: from, to: to) {
        case .installed: break
        case .supported: throw LocalizationError.languagesNotInstalled(from: source, to: target)
        default: throw LocalizationError.unsupported(from: source, to: target)
        }

        let session = TranslationSession(installedSource: from, target: to)
        for (done, index) in missing.enumerated() {
            try Task.checkCancellation()
            let response = try await session.translate(project.scenes[index].text)
            project.scenes[index].translations[target] = response.targetText
            progress?(done + 1, missing.count)
        }
        return project
    }

    /// The story as it plays in `language`: scene texts swapped for their translations, and each
    /// scene long enough for its narration (`narration[i]` seconds, nil without a voice).
    public static func project(_ project: StoryProject, in language: String?, narration: [Double?] = [],
                               settings: RenderSettings) -> StoryProject {
        var localized = project
        for index in localized.scenes.indices {
            if let language, let text = localized.scenes[index].translations[language] {
                localized.scenes[index].text = text
            }
            guard index < narration.count, let voice = narration[index], voice > 0 else { continue }
            let scene = localized.scenes[index]
            let current = scene.duration
                ?? max(Timeline.autoDuration(for: scene.text, settings: settings), scene.activeClip?.duration ?? 0)
            // The voice starts after the transition in and ends before the transition out.
            localized.scenes[index].duration = max(current, voice + settings.transitionDuration * 2 + 0.6)
        }
        return localized
    }

    /// When each scene's narration starts: just after its transition in.
    public static func narrationStarts(_ timeline: Timeline) -> [Double] {
        timeline.scenes.map { $0.start + $0.transitionDuration + 0.2 }
    }
}

/// Reads text aloud with a system voice into an AAC file.
public enum Narrator {
    /// The best installed voice for a language: premium, then enhanced, then any.
    public static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let base = language.split(separator: "-").first.map(String.init) ?? language
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language == language || $0.language.hasPrefix(base + "-") || $0.language == base
        }
        let rank: (AVSpeechSynthesisVoice) -> Int = { voice in
            switch voice.quality {
            case .premium: 3
            case .enhanced: 2
            default: 1
            }
        }
        // Prefer the voice of the user's own region ("en-US" on a US Mac), then quality.
        let region = Locale.current.region?.identifier
        return voices.max { a, b in
            let aLocal = region.map { a.language.hasSuffix("-" + $0) } ?? false
            let bLocal = region.map { b.language.hasSuffix("-" + $0) } ?? false
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return !aLocal && bLocal
        }
    }

    /// Writes `text` spoken in `language` to `url` (.m4a) and returns its length in seconds
    /// (0 when there is nothing to say or no voice for the language).
    public static func record(_ text: String, language: String, to url: URL) async throws -> Double {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        // No voice for the language: that video stays silent rather than read with a wrong accent.
        guard let voice = voice(for: language) else { return 0 }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = voice
        let recording = Recording(url: url)
        return try await withCheckedThrowingContinuation { continuation in
            recording.continuation = continuation
            recording.synthesizer.delegate = recording
            recording.synthesizer.write(utterance) { buffer in
                recording.receive(buffer)
            }
        }
    }

    /// Keeps the synthesizer alive while it writes and finishes exactly once: on the empty last
    /// buffer or on the delegate's "finished", whichever comes first.
    private final class Recording: NSObject, AVSpeechSynthesizerDelegate, @unchecked Sendable {
        let url: URL
        let synthesizer = AVSpeechSynthesizer()
        var continuation: CheckedContinuation<Double, Error>?
        private var file: AVAudioFile?
        private var frames: AVAudioFramePosition = 0
        private var sampleRate: Double = 0
        private let lock = NSLock()

        init(url: URL) {
            self.url = url
        }

        func receive(_ buffer: AVAudioBuffer) {
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            guard pcm.frameLength > 0 else { return finish(nil) }
            var failure: Error?
            lock.withLock {
                guard continuation != nil else { return }
                do {
                    if file == nil {
                        let settings: [String: Any] = [
                            AVFormatIDKey: kAudioFormatMPEG4AAC,
                            AVSampleRateKey: pcm.format.sampleRate,
                            AVNumberOfChannelsKey: pcm.format.channelCount,
                            AVEncoderBitRateKey: 96_000,
                        ]
                        file = try AVAudioFile(forWriting: url, settings: settings,
                                               commonFormat: pcm.format.commonFormat,
                                               interleaved: pcm.format.isInterleaved)
                        sampleRate = pcm.format.sampleRate
                    }
                    try file?.write(from: pcm)
                    frames += AVAudioFramePosition(pcm.frameLength)
                } catch {
                    failure = error
                }
            }
            if let failure { finish(failure) }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            // Normally the empty last buffer ends the recording; this is the fallback, a moment later
            // so buffers still on their way get written first.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { self.finish(nil) }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            finish(CancellationError())
        }

        private func finish(_ error: Error?) {
            lock.lock()
            let continuation = continuation
            self.continuation = nil
            file = nil  // closes the file
            let seconds = sampleRate > 0 ? Double(frames) / sampleRate : 0
            lock.unlock()
            if let error {
                continuation?.resume(throwing: error)
            } else {
                continuation?.resume(returning: seconds)
            }
        }
    }
}

/// Puts audio clips (the mixed soundtrack, or narration clips) under a finished video, each at its start time,
/// without re-encoding the picture.
public enum NarrationMixer {
    public static func mix(video: URL, clips: [(url: URL, start: Double)], to output: URL) async throws {
        let asset = AVURLAsset(url: video)
        let composition = AVMutableComposition()
        guard let source = try await asset.loadTracks(withMediaType: .video).first,
              let videoTrack = composition.addMutableTrack(withMediaType: .video,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid),
              let audioTrack = composition.addMutableTrack(withMediaType: .audio,
                                                           preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw StoryError.export("the video has no picture track") }

        let duration = try await asset.load(.duration)
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
        videoTrack.preferredTransform = try await source.load(.preferredTransform)

        var audioEnd = CMTime.zero
        for clip in clips {
            let audio = AVURLAsset(url: clip.url)
            guard let track = try await audio.loadTracks(withMediaType: .audio).first else { continue }
            // Inserting before the current end would push later clips back, so a late clip waits its turn.
            let start = CMTimeMaximum(CMTime(seconds: clip.start, preferredTimescale: 600), audioEnd)
            guard start < duration else { continue }
            let length = CMTimeMinimum(try await audio.load(.duration), duration - start)
            try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: start)
            audioEnd = start + length
        }

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw StoryError.export("can't add the narration")
        }
        try await session.export(to: output, as: .mp4)
    }
}
