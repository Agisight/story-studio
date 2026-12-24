import Foundation
import MLX

/// Keeps track of the MLX models this app holds in memory (Gemma, Stable Audio…) and frees them
/// when they aren't needed: on a 16 GB Mac only one stays loaded at a time, an unused one is
/// unloaded after a few idle minutes, and all of them go when macOS reports memory pressure.
///
/// A model tells it `willLoad` before loading, `didLoad` after, wraps each use in
/// `beginUse`/`endUse`, and calls `didUnload` when it lets go of its weights.
@MainActor
final class ModelMemory {
    static let shared = ModelMemory()

    /// A loaded model that isn't used for this long is unloaded.
    static let idleTimeout: TimeInterval = 5 * 60

    private struct Holder {
        let unload: @Sendable () async -> Void
        var lastUse = Date()
        var uses = 0
    }

    private var holders: [String: Holder] = [:]
    private var idleTask: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?

    /// Models in memory right now, by name.
    var loadedModels: [String] { holders.keys.sorted() }

    /// Called once at launch. MLX keeps freed GPU buffers in its own cache for reuse; without a limit
    /// that cache can grow to most of the Mac's memory after a big generation and stay there.
    func start() {
        MLX.Memory.cacheLimit = MemoryInfo.isSmallMac ? 512 * 1_048_576 : 2 * 1_073_741_824
        guard pressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.unloadIdle(olderThan: 0) }
            }
        }
        source.resume()
        pressure = source
    }

    /// Before a model loads. On a 16 GB Mac every other model that isn't working right now is unloaded first.
    func willLoad(_ name: String) async {
        guard MemoryInfo.isSmallMac else { return }
        for (other, holder) in holders where other != name && holder.uses == 0 {
            holders[other] = nil
            await holder.unload()
        }
        MLX.Memory.clearCache()
    }

    func didLoad(_ name: String, unload: @escaping @Sendable () async -> Void) {
        holders[name] = Holder(unload: unload)
        scheduleIdleCheck()
    }

    func didUnload(_ name: String) {
        holders[name] = nil
        MLX.Memory.clearCache()
    }

    /// The model is working: it isn't unloaded for being idle until `endUse`.
    func beginUse(_ name: String) {
        holders[name]?.uses += 1
        holders[name]?.lastUse = Date()
    }

    func endUse(_ name: String) {
        guard var holder = holders[name] else { return }
        holder.uses = max(holder.uses - 1, 0)
        holder.lastUse = Date()
        holders[name] = holder
        // What a generation left in MLX's cache isn't needed until the next one.
        MLX.Memory.clearCache()
    }

    /// Unloads every model that isn't working right now, e.g. before Wan starts.
    func unloadAll() async {
        await unloadIdle(olderThan: 0)
    }

    private func unloadIdle(olderThan seconds: TimeInterval) async {
        let now = Date()
        for (name, holder) in holders where holder.uses == 0 && now.timeIntervalSince(holder.lastUse) >= seconds {
            holders[name] = nil
            await holder.unload()
        }
        MLX.Memory.clearCache()
    }

    private func scheduleIdleCheck() {
        guard idleTask == nil else { return }
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard let self, !Task.isCancelled else { return }
                await self.unloadIdle(olderThan: Self.idleTimeout)
                if self.holders.isEmpty {
                    self.idleTask = nil
                    return
                }
            }
        }
    }
}
