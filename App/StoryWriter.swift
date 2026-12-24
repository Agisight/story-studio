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

    func split(_ story: String, status: @escaping @Sendable (String) -> Void) async throws -> StoryScript {
        let container = try await loadedContainer(status: status)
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

    /// Frees the model's memory (about 4 GB) before heavy work such as Wan.
    func unload() {
        container = nil
    }

    private func loadedContainer(status: @escaping @Sendable (String) -> Void) async throws -> ModelContainer {
        if let container { return container }
        status("Loading \(Self.modelName)…")
        // The macro reads the progress handler only as a labelled argument, not as a trailing closure.
        let loaded = try await #huggingFaceLoadModelContainer(configuration: Self.model, progressHandler: { progress in
            let percent = Int(progress.fractionCompleted * 100)
            status(percent < 100 ? "Downloading \(Self.modelName) once: \(percent)%" : "Loading \(Self.modelName)…")
        })
        container = loaded
        return loaded
    }
}
