import Foundation
import Observation

/// Watches the Hugging Face cache grow while a model downloads, because the tool only counts
/// finished files and a single file can be several GB.
@MainActor
@Observable
final class DownloadMeter {
    private(set) var downloaded: Int64 = 0
    private(set) var bytesPerSecond: Double = 0
    /// Total size from Hugging Face, and what was already there before this run.
    var expected: Int64?
    var alreadyCached: Int64 = 0

    /// Hugging Face's cache folder name for a repo: `models--Org--Name`.
    nonisolated static func cacheName(of repo: String) -> String {
        "models--" + repo.replacingOccurrences(of: "/", with: "--")
    }
    @ObservationIgnored private var task: Task<Void, Never>?

    nonisolated static var cacheFolder: URL {
        let environment = ProcessInfo.processInfo.environment
        if let hub = environment["HF_HUB_CACHE"] { return URL(fileURLWithPath: hub) }
        if let home = environment["HF_HOME"] { return URL(fileURLWithPath: home).appendingPathComponent("hub") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub")
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            let folder = Self.cacheFolder
            let baseline = await Self.size(of: folder)
            var last = baseline
            var lastTime = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let now = await Self.size(of: folder)
                let time = Date()
                guard let self else { return }
                self.downloaded = max(now - baseline, 0)
                let rate = Double(now - last) / max(time.timeIntervalSince(lastTime), 0.1)
                // Smooth so the number doesn't jump around.
                self.bytesPerSecond = self.bytesPerSecond == 0 ? max(rate, 0) : self.bytesPerSecond * 0.6 + max(rate, 0) * 0.4
                last = now
                lastTime = time
            }
        }
    }

    /// Stops watching (the download phase ended) but keeps the known total for this run.
    func stop() {
        task?.cancel()
        task = nil
        bytesPerSecond = 0
    }

    func reset() {
        stop()
        expected = nil
        alreadyCached = 0
        downloaded = 0
    }

    /// Includes partly downloaded `.incomplete` blobs, so the number grows smoothly.
    nonisolated static func size(of folder: URL) async -> Int64 {
        await Task.detached(priority: .utility) { Self.sizeNow(of: folder) }.value
    }

    /// Synchronous on purpose: directory enumeration can't be iterated in an async context.
    nonisolated static func sizeNow(of folder: URL) -> Int64 {
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// Whole-download fraction when the total is known.
    var fraction: Double? {
        guard let expected, expected > 0 else { return nil }
        return min(Double(alreadyCached + downloaded) / Double(expected), 1)
    }

    var summary: String? {
        guard downloaded > 0 || expected != nil else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        var text: String
        if let expected, expected > 0 {
            let done = min(alreadyCached + downloaded, expected)
            text = "\(formatter.string(fromByteCount: done)) of \(formatter.string(fromByteCount: expected))"
            if bytesPerSecond > 1024 * 64 {
                let left = Double(expected - done) / bytesPerSecond
                text += " · about \(GenerationProgressView.clock(left)) left"
            }
        } else {
            text = "\(formatter.string(fromByteCount: downloaded)) downloaded"
        }
        if bytesPerSecond > 1024 { text += " · \(formatter.string(fromByteCount: Int64(bytesPerSecond)))/s" }
        return text
    }
}
