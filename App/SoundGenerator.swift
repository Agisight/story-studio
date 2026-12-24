import Foundation
import HuggingFace
import MLX
import MLXAudioCore
import MLXAudioTTS
import Observation
import StoryEngine

/// Makes sound effects on this Mac from a few English words, with Stable Audio 3 Small through MLX
/// (mlx-audio-swift). The model downloads once (about 3.5 GB) and stays loaded until heavy work needs the memory.
@MainActor
@Observable
final class SoundGenerator {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case loading
        case generating
    }

    private(set) var phase: Phase = .idle
    private(set) var isDownloaded = SoundGenerator.modelIsOnDisk
    @ObservationIgnored private let maker = SoundMaker()

    var isBusy: Bool { phase != .idle }

    /// Makes one sound and saves it into the story's Sounds folder. Downloads the model first if needed.
    func make(prompt: String, duration: Double, kind: SoundKind, storyFolder: URL) async throws -> SceneSound {
        guard !isBusy else { throw SoundGeneratorError.busy }
        defer { phase = .idle }
        let text = GeneratedSound.prompt(from: prompt)
        guard !text.isEmpty else { throw SoundGeneratorError.noPrompt }
        if !(await maker.isLoaded) {
            phase = isDownloaded ? .loading : .downloading(0)
            try await maker.load { [weak self] fraction in
                guard let self else { return }
                self.phase = fraction < 1 ? .downloading(fraction) : .loading
            }
            isDownloaded = true
        }
        phase = .generating
        ModelMemory.shared.beginUse(SoundMaker.name)
        defer { ModelMemory.shared.endUse(SoundMaker.name) }
        let file = GeneratedSound.fileURL(in: storyFolder, prompt: text)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await maker.make(prompt: text, duration: duration, seed: UInt64.random(in: 0...UInt64(UInt32.max)), to: file)
        return GeneratedSound.sceneSound(file: file, prompt: text, duration: duration, kind: kind)
    }

    /// Frees the model's memory (about 3.5 GB) before heavy work such as Wan.
    func unload() async {
        await maker.unload()
    }

    /// Deletes the downloaded model; it downloads again the next time a sound is made.
    func removeModel() async {
        await maker.unload()
        try? FileManager.default.removeItem(at: Self.modelFolder)
        isDownloaded = Self.modelIsOnDisk
    }

    /// Where mlx-audio keeps the model: `~/.cache/huggingface/hub/mlx-audio/mlx-community_stable-audio-3-small-sfx`.
    nonisolated static var modelFolder: URL {
        HubCache.default.cacheDirectory
            .appendingPathComponent("mlx-audio", isDirectory: true)
            .appendingPathComponent(GeneratedSound.effectsModel.replacingOccurrences(of: "/", with: "_"), isDirectory: true)
    }

    nonisolated static var modelIsOnDisk: Bool {
        let folder = modelFolder
        let fm = FileManager.default
        return fm.fileExists(atPath: folder.appendingPathComponent("config.json").path)
            && fm.fileExists(atPath: folder.appendingPathComponent("model.safetensors").path)
    }
}

/// Holds the model off the main thread: making a sound takes a few seconds of GPU work.
private actor SoundMaker {
    /// How the model is known to `ModelMemory`.
    static let name = "Stable Audio 3 (effects)"

    private var model: StableAudio3Model?

    var isLoaded: Bool { model != nil }

    func load(progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard model == nil else { return }
        // On a 16 GB Mac the story model makes room first.
        await ModelMemory.shared.willLoad(Self.name)
        guard let repo = Repo.ID(rawValue: GeneratedSound.effectsModel) else { throw SoundGeneratorError.noModel }
        let cache = HubCache.default
        let folder = try await ModelUtils.resolveOrDownloadModel(
            client: HubClient(cache: cache), cache: cache, repoID: repo, requiredExtension: "safetensors",
            progressHandler: { value in progress(value.fractionCompleted) })
        await progress(1)
        model = try await StableAudio3Model.fromModelDirectory(folder)
        await ModelMemory.shared.didLoad(Self.name) { [weak self] in await self?.unload() }
    }

    func make(prompt: String, duration: Double, seed: UInt64, to url: URL) throws {
        guard let model else { throw SoundGeneratorError.noModel }
        let audio = try model.generate(text: prompt,
                                       options: StableAudio3GenerationOptions(duration: duration, seed: seed))
        // Shape (frames, channels), row by row: that is already L R L R ….
        let channels = audio.ndim > 1 ? audio.dim(1) : 1
        let samples = audio.asArray(Float.self)
        MLX.Memory.clearCache()
        try GeneratedSound.writeWAV(interleaved: samples, channels: channels,
                                    sampleRate: Double(model.sampleRate), to: url)
    }

    func unload() async {
        guard model != nil else { return }
        model = nil
        await ModelMemory.shared.didUnload(Self.name)
    }
}

enum SoundGeneratorError: LocalizedError {
    case busy
    case noPrompt
    case noModel

    var errorDescription: String? {
        switch self {
        case .busy: "A sound is already being made."
        case .noPrompt: "Describe the sound in a few English words, for example “rain on a tin roof”."
        case .noModel: "The sound model isn't loaded."
        }
    }
}
