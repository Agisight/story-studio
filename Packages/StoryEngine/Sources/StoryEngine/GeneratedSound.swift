import AVFoundation
import Foundation

/// A sound made on this Mac from a few words ("rain on a tin roof"), saved into the story like a
/// downloaded one. The model itself runs in the app (MLX); this part only stores and describes the result.
public enum GeneratedSound {
    /// The sound-effects model: Stable Audio 3 Small SFX, converted to MLX. About 3.5 GB on disk.
    public static let effectsModel = "mlx-community/stable-audio-3-small-sfx"
    /// Its twin trained on music: same size, same code, a separate download.
    public static let musicModel = "mlx-community/stable-audio-3-small-music"
    public static let modelName = "Stable Audio 3 Small"
    public static let modelBytes: Int64 = 3_492_000_000

    public static func model(for kind: SoundKind) -> String {
        kind == .music ? musicModel : effectsModel
    }

    /// Lengths offered in the picker. The model can make up to 120 s; sounds and music loop, so short is enough.
    public static func durations(for kind: SoundKind) -> [Double] {
        kind == .music ? [15, 30, 60] : [3, 5, 10, 20]
    }

    /// Writes interleaved samples (L R L R …, -1…1) as a 16-bit WAV file.
    public static func writeWAV(interleaved samples: [Float], channels: Int, sampleRate: Double, to url: URL) throws {
        guard channels > 0, !samples.isEmpty,
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate,
                                         channels: AVAudioChannelCount(channels), interleaved: false)
        else { throw GeneratedSoundError.empty }
        let frames = samples.count / channels
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let data = buffer.floatChannelData
        else { throw GeneratedSoundError.empty }
        buffer.frameLength = AVAudioFrameCount(frames)
        for channel in 0..<channels {
            let target = data[channel]
            for frame in 0..<frames {
                target[frame] = max(-1, min(1, samples[frame * channels + channel]))
            }
        }
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        // The file is closed when it goes out of scope, at the end of this block.
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings,
                                       commonFormat: .pcmFormatFloat32, interleaved: false)
            try file.write(from: buffer)
        }
    }

    /// `<story>/Sounds/made-rain-on-a-tin-roof-1735080000.wav`
    public static func fileURL(in storyFolder: URL, prompt: String, date: Date = Date(), fileExtension: String = "wav") -> URL {
        let words = prompt.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .prefix(6)
            .joined(separator: "-")
        let name = "made-\(words.isEmpty ? "sound" : String(words.prefix(48)))-\(Int(date.timeIntervalSince1970))"
        return storyFolder.appendingPathComponent("Sounds", isDirectory: true)
            .appendingPathComponent("\(name).\(fileExtension)")
    }

    /// The scene sound for a generated file: the prompt is its title, the model its author.
    public static func sceneSound(file: URL, prompt: String, duration: Double, kind: SoundKind) -> SceneSound {
        let credit = SoundCredit(title: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                 author: modelName, source: "Made on this Mac",
                                 pageURL: URL(string: "https://huggingface.co/\(model(for: kind))"),
                                 license: .generated)
        // Rain, wind and crowds should last the whole scene; a door or a bark plays once.
        return SceneSound(fileURL: file, duration: duration, volume: kind == .music ? 0.35 : 0.8,
                          loops: kind == .music || duration >= 10, credit: credit)
    }

    /// Stable Audio is trained on English captions; a short English prompt works best.
    public static func prompt(from text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).joined(separator: " ")
    }
}

public enum GeneratedSoundError: LocalizedError {
    case empty

    public var errorDescription: String? {
        switch self {
        case .empty: "The model made no sound. Try other words."
        }
    }
}
