import Foundation
import HuggingFace
import MLX
import MLXAudioCore
import MLXAudioTTS
import Observation
import StoryEngine

/// Makes sound effects and music on this Mac from a few English words, with Stable Audio 3 Small through MLX
/// (mlx-audio-swift). Effects and music are two models of about 3.5 GB each; each downloads once, and only
/// one is kept in memory, until heavy work needs it.
@MainActor
@Observable
final class SoundGenerator {
    enum Phase: Equatable {
        case idle
        case downloading(Double)
        case loading
        case generating
        /// Waiting for Lyria in the cloud.
        case cloud
    }

    private(set) var phase: Phase = .idle
    /// Which models are on disk, by kind.
    private(set) var downloaded: Set<SoundKind> = Set(SoundKind.allCases.filter(SoundGenerator.modelIsOnDisk))
    @ObservationIgnored private let maker = SoundMaker()

    var isBusy: Bool { phase != .idle }

    func isDownloaded(_ kind: SoundKind) -> Bool { downloaded.contains(kind) }

    /// Makes one sound and saves it into the story's Sounds folder. Downloads the model first if needed.
    func make(prompt: String, duration: Double, kind: SoundKind, storyFolder: URL) async throws -> SceneSound {
        guard !isBusy else { throw SoundGeneratorError.busy }
        defer { phase = .idle }
        let text = GeneratedSound.prompt(from: prompt)
        guard !text.isEmpty else { throw SoundGeneratorError.noPrompt }
        let repo = GeneratedSound.model(for: kind)
        if await maker.loadedRepo != repo {
            phase = isDownloaded(kind) ? .loading : .downloading(0)
            try await maker.load(repo) { [weak self] fraction in
                guard let self else { return }
                self.phase = fraction < 1 ? .downloading(fraction) : .loading
            }
            downloaded.insert(kind)
        }
        phase = .generating
        ModelMemory.shared.beginUse(repo)
        defer { ModelMemory.shared.endUse(repo) }
        let file = GeneratedSound.fileURL(in: storyFolder, prompt: text)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try await maker.make(prompt: text, duration: duration, seed: UInt64.random(in: 0...UInt64(UInt32.max)), to: file)
        return GeneratedSound.sceneSound(file: file, prompt: text, duration: duration, kind: kind)
    }

    /// Music from Lyria through the Gemini API: paid, so the picker asks first and shows the price.
    func makeWithLyria(prompt: String, model: LyriaMusic.Model, apiKey: String, storyFolder: URL) async throws -> SceneSound {
        guard !isBusy else { throw SoundGeneratorError.busy }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw SoundGeneratorError.noPrompt }
        phase = .cloud
        defer { phase = .idle }
        return try await LyriaMusic(apiKey: apiKey, model: model).make(prompt: prompt, storyFolder: storyFolder)
    }

    /// Frees the model's memory (about 3.5 GB) before heavy work such as Wan.
    func unload() async {
        await maker.unload()
    }

    /// Deletes the downloaded model; it downloads again the next time a sound is made.
    func removeModel(_ kind: SoundKind) async {
        await maker.unload()
        try? FileManager.default.removeItem(at: Self.modelFolder(kind))
        if !Self.modelIsOnDisk(kind) { downloaded.remove(kind) }
    }

    /// Where mlx-audio keeps a model: `~/.cache/huggingface/hub/mlx-audio/mlx-community_stable-audio-3-small-sfx`.
    nonisolated static func modelFolder(_ kind: SoundKind) -> URL {
        HubCache.default.cacheDirectory
            .appendingPathComponent("mlx-audio", isDirectory: true)
            .appendingPathComponent(GeneratedSound.model(for: kind).replacingOccurrences(of: "/", with: "_"),
                                    isDirectory: true)
    }

    nonisolated static func modelIsOnDisk(_ kind: SoundKind) -> Bool {
        let folder = modelFolder(kind)
        let fm = FileManager.default
        return fm.fileExists(atPath: folder.appendingPathComponent("config.json").path)
            && fm.fileExists(atPath: folder.appendingPathComponent("model.safetensors").path)
    }
}

/// Holds the model off the main thread: making a sound takes a few seconds of GPU work.
private actor SoundMaker {
    private var model: StableAudio3Model?
    private(set) var loadedRepo: String?

    /// Loads one model; the other one (effects or music) leaves memory first.
    func load(_ name: String, progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        guard loadedRepo != name else { return }
        await unload()
        // On a 16 GB Mac the story model makes room first. Each model is known to ModelMemory by its repo.
        await ModelMemory.shared.willLoad(name)
        guard let repo = Repo.ID(rawValue: name) else { throw SoundGeneratorError.noModel }
        let cache = HubCache.default
        let folder = try await ModelUtils.resolveOrDownloadModel(
            client: HubClient(cache: cache), cache: cache, repoID: repo, requiredExtension: "safetensors",
            progressHandler: { value in progress(value.fractionCompleted) })
        await progress(1)
        model = try await StableAudio3Model.fromModelDirectory(folder)
        loadedRepo = name
        await ModelMemory.shared.didLoad(name) { [weak self] in await self?.unload() }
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
        guard let repo = loadedRepo else { return }
        model = nil
        loadedRepo = nil
        await ModelMemory.shared.didUnload(repo)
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
