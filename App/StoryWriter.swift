import Foundation
import HuggingFace
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import StoryEngine
import Tokenizers

/// Splits a story into scenes with a language model that runs on this Mac through MLX (mlx-swift-lm).
/// The model downloads once from Hugging Face into ~/.cache/huggingface and stays loaded afterwards.
actor StoryWriter {
    /// Gemma 4 E4B instruct, 4-bit: reads Russian and many other languages, fits a 16 GB Mac.
    static let model = LLMRegistry.gemma4_e4b_it_4bit
    static let modelName = "Gemma 4 E4B"

    private var container: ModelContainer?
    private var loading: Task<ModelContainer, Error>?

    func split(_ story: String, status: @escaping @Sendable (String) -> Void) async throws -> StoryScript {
        let container = try await loadedContainer(status: status)
        await ModelMemory.shared.beginUse(Self.modelName)
        defer { Task { @MainActor in ModelMemory.shared.endUse(Self.modelName) } }
        status("Splitting the story into scenes…")
        let session = ChatSession(container, instructions: StoryScript.instructions,
                                  generateParameters: GenerateParameters(maxTokens: 3000, temperature: 0.3),
                                  additionalContext: ["enable_thinking": false])
        let answer = try await session.respond(to: story)
        if let script = try? StoryScript.parse(answer) { return script }
        // A model sometimes wraps the JSON in prose; one reminder is usually enough.
        status("Asking the model once more…")
        return try StoryScript.parse(try await session.respond(to: "Answer again with the JSON object only."))
    }

    /// One answer to one request, for voice edits. Every request starts fresh: it brings the story as it is now.
    func answer(_ request: String, instructions: String, status: @escaping @Sendable (String) -> Void) async throws -> String {
        let container = try await loadedContainer(status: status)
        await ModelMemory.shared.beginUse(Self.modelName)
        defer { Task { @MainActor in ModelMemory.shared.endUse(Self.modelName) } }
        status("Thinking…")
        let session = ChatSession(container, instructions: instructions,
                                  generateParameters: GenerateParameters(maxTokens: 800, temperature: 0.1),
                                  additionalContext: ["enable_thinking": false])
        return try await session.respond(to: request)
    }

    /// Downloads the model the first time and loads it.
    func load(status: @escaping @Sendable (String) -> Void) async throws {
        _ = try await loadedContainer(status: status)
    }

    /// The model's files are on this Mac, so using it downloads nothing.
    static var isDownloaded: Bool {
        let snapshots = DownloadMeter.cacheFolder
            .appendingPathComponent(DownloadMeter.cacheName(of: model.name)).appendingPathComponent("snapshots")
        let files = FileManager.default.enumerator(at: snapshots, includingPropertiesForKeys: nil)
        return files?.contains { ($0 as? URL)?.pathExtension == "safetensors" } ?? false
    }

    /// Frees the model's memory (about 4 GB) before heavy work such as Wan, or after it sat unused.
    func unload() async {
        guard container != nil else { return }
        container = nil
        await ModelMemory.shared.didUnload(Self.modelName)
    }

    private func loadedContainer(status: @escaping @Sendable (String) -> Void) async throws -> ModelContainer {
        if let container { return container }
        // Voice and "New Story" can ask at the same moment: load once.
        if let loading { return try await loading.value }
        let task = Task { () throws -> ModelContainer in
            // On a 16 GB Mac the sound model makes room first.
            await ModelMemory.shared.willLoad(Self.modelName)
            status("Loading \(Self.modelName)…")
            // The macro reads the progress handler only as a labelled argument, not as a trailing closure.
            return try await #huggingFaceLoadModelContainer(configuration: Self.model, progressHandler: { progress in
                let percent = Int(progress.fractionCompleted * 100)
                status(percent < 100 ? "Downloading \(Self.modelName) once: \(percent)%" : "Loading \(Self.modelName)…")
            })
        }
        loading = task
        defer { loading = nil }
        let loaded = try await task.value
        container = loaded
        await ModelMemory.shared.didLoad(Self.modelName) { [weak self] in await self?.unload() }
        return loaded
    }
}
