import Foundation

/// Asks Hugging Face how much a model repo weighs before anything is downloaded.
/// Counts the same files mlx-video fetches: `*.safetensors` and `*.json`.
public enum ModelSizeProbe {
    public struct Info: Sendable, Equatable {
        public var bytes: Int64
        public var files: Int
    }

    private struct Entry: Decodable {
        struct LFS: Decodable { let size: Int64 }
        let type: String
        let path: String
        let size: Int64?
        let lfs: LFS?
    }

    public static func size(of repo: String, suffixes: [String] = [".safetensors", ".json"]) async throws -> Info {
        let escaped = repo.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        guard let url = URL(string: "https://huggingface.co/api/models/\(escaped)/tree/main?recursive=true") else {
            throw URLError(.badURL)
        }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw AnimationError.notConfigured("Hugging Face answered \(http.statusCode) for \(repo).")
        }
        return total(of: try JSONDecoder().decode([Entry].self, from: data), suffixes: suffixes)
    }

    private static func total(of entries: [Entry], suffixes: [String] = [".safetensors", ".json"]) -> Info {
        let files = entries.filter { entry in entry.type == "file" && suffixes.contains { entry.path.hasSuffix($0) } }
        return Info(bytes: files.reduce(0) { $0 + ($1.lfs?.size ?? $1.size ?? 0) }, files: files.count)
    }

    /// For tests: the same sum from a raw API answer.
    public static func total(fromJSON data: Data) throws -> Info {
        total(of: try JSONDecoder().decode([Entry].self, from: data))
    }
}
