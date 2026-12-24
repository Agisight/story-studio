#if DEBUG
import Darwin
import Foundation
import MLX
import StoryEngine

/// Debug only: `StoryStudio --measure-memory` loads the story model, makes a sound and music, gets ready
/// for Wan as the app does, writes how much memory the app holds after each step, then quits.
/// Output: $STORY_STUDIO_MEASURE_OUT or /tmp/story-studio-memory.json.
@MainActor
enum MemoryProbe {
    static func startIfAsked(_ model: StudioModel, prepareForWan: @escaping @MainActor () async -> Void) {
        guard CommandLine.arguments.contains("--measure-memory") else { return }
        Task { await run(model, prepareForWan: prepareForWan) }
    }

    private static func run(_ model: StudioModel, prepareForWan: @MainActor () async -> Void) async {
        var steps: [[String: Any]] = []
        func note(_ name: String) {
            steps.append([
                "step": name,
                "footprintMB": footprint() / 1_048_576,
                "mlxActiveMB": MLX.Memory.activeMemory / 1_048_576,
                "mlxCacheMB": MLX.Memory.cacheMemory / 1_048_576,
                "macAvailableMB": (MemoryInfo.available ?? 0) / 1_048_576,
            ])
            print("[measure] \(steps.last!)")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("story-studio-measure-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try await Task.sleep(for: .seconds(3))
            note("idle")
            _ = try await model.storyWriter.split("A small cat finds a lost key in the snow. She brings it home to an old man. He opens a box full of letters from his daughter.") { _ in }
            note("after story split (Gemma)")
            _ = try await model.soundGenerator.make(prompt: "rain on a tin roof", duration: 3, kind: .effect, storyFolder: folder)
            note("after sound effect")
            _ = try await model.soundGenerator.make(prompt: "calm piano melody", duration: 5, kind: .music, storyFolder: folder)
            note("after music")
            note("what the Wan memory check sees (old app checks here)")
            await prepareForWan()
            try await Task.sleep(for: .seconds(2))
            note("after getting ready for Wan")
        } catch {
            steps.append(["error": error.localizedDescription])
        }
        let out = ProcessInfo.processInfo.environment["STORY_STUDIO_MEASURE_OUT"] ?? "/tmp/story-studio-memory.json"
        if let data = try? JSONSerialization.data(withJSONObject: steps, options: [.prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: out))
        }
        try? FileManager.default.removeItem(at: folder)
        exit(0)
    }

    /// What Activity Monitor shows as the app's memory.
    private static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
}
#endif
