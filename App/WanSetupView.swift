import AppKit
import StoryEngine
import SwiftUI

/// Installs mlx-video (if needed) and the Wan2.2 TI2V-5B model, keeping progress for the sheet.
@MainActor
@Observable
final class WanSetup {
    enum State: Equatable {
        case idle
        case running(Int)
        case finished
        case failed(String)
    }

    /// 0 = mlx-video itself, then the Wan steps.
    var steps: [String] {
        ["Install mlx-video"] + WanModelInstaller.Step.steps(ready: isReady).map { $0.title(ready: isReady) }
    }
    /// A copy already converted to MLX exists, so nothing is converted on this Mac.
    var isReady: Bool { variant.readyRepo != nil }
    var repo: String { variant.readyRepo ?? variant.repo }

    private(set) var state: State = .idle
    private(set) var log: [String] = []
    private(set) var size: ModelSizeProbe.Info?
    /// Which Wan model this sheet installs.
    var variant: WanModelInstaller.Variant = .ti2v5B {
        didSet { if variant != oldValue { size = nil } }
    }
    private(set) var freeDisk: Int64?
    var pendingSceneID: UUID?
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// Converting: originals + converted copy exist together until cleanup, about 1.6 × the download.
    var neededDuringSetup: Int64? { size.map { isReady ? $0.bytes : $0.bytes * 16 / 10 } }
    /// Converting: T5 and VAE stay, the transformer shrinks to 4-bit, roughly 60 % of the download.
    var keptAfterSetup: Int64? { size.map { isReady ? $0.bytes : $0.bytes * 6 / 10 } }
    var hasRoom: Bool {
        guard let needed = neededDuringSetup, let freeDisk else { return true }
        return freeDisk >= needed
    }

    func checkSize() {
        freeDisk = (try? FileManager.default.homeDirectoryForCurrentUser
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        guard size == nil else { return }
        Task {
            size = try? await ModelSizeProbe.size(of: repo, suffixes: [".safetensors", ".json", ".pth"])
        }
    }

    func start(onFinish: @escaping () -> Void) {
        guard !isRunning else { return }
        log = []
        state = .running(0)
        let variant = variant
        task = Task {
            do {
                let tools = MLXVideoInstaller()
                if tools.installedExecutable == nil {
                    _ = try await tools.install(step: { _ in }, log: { line in
                        Task { @MainActor [weak self] in self?.append(line) }
                    })
                }
                let wan = WanModelInstaller(variant: variant, python: tools.python)
                _ = try await wan.install(step: { step in
                    Task { @MainActor [weak self] in
                        if self?.isRunning == true { self?.state = .running(step.rawValue + 1) }
                    }
                }, log: { line in
                    Task { @MainActor [weak self] in self?.append(line) }
                })
                state = .finished
                onFinish()
            } catch {
                state = Task.isCancelled || error is CancellationError ? .idle : .failed(error.localizedDescription)
            }
        }
    }

    func cancel() { task?.cancel() }

    private func append(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != log.last else { return }
        log.append(trimmed)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}

struct WanSetupView: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var setup: WanSetup { model.wanSetup }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars").font(.largeTitle).foregroundStyle(.purple)
                VStack(alignment: .leading) {
                    Text("Set up \(VideoModelOption.title(of: setup.variant)) on this Mac").font(.title2.bold())
                    Text(setup.variant == .ti2v5B
                         ? "A light image-to-video model (5 billion parameters) that fits a 16 GB Mac. Free, runs fully on this Mac."
                         : "Two 14-billion-parameter models for smoother motion. Free and on this Mac, but it needs a lot of memory and disk.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(setup.steps.enumerated()), id: \.offset) { index, title in
                    HStack(spacing: 8) {
                        icon(for: index).frame(width: 18)
                        Text(title).foregroundStyle(isDone(index) || isCurrent(index) ? .primary : .secondary)
                    }
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))

            if setup.log.isEmpty { sizes } else { logView }

            if case .failed(let message) = setup.state {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
            }
            if case .finished = setup.state {
                Label("Ready. \(VideoModelOption.title(of: setup.variant)) is now the generator.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }

            HStack {
                Spacer()
                if setup.isRunning {
                    Button("Stop") { setup.cancel() }
                } else if case .finished = setup.state {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Not now") {
                        setup.pendingSceneID = nil
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button(setup.state == .idle ? "Install" : "Try Again") {
                        setup.start { model.wanSetupFinished() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!setup.hasRoom)
                }
            }
        }
        .padding(24)
        .frame(width: 580)
        .interactiveDismissDisabled(setup.isRunning)
        .task { setup.checkSize() }
    }

    private var sizes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Space on disk").font(.headline)
            if let size = setup.size, let needed = setup.neededDuringSetup, let kept = setup.keptAfterSetup {
                Text("• Download: \(ModelsView.bytes(size.bytes)) (\(size.files) files from \(setup.repo) on Hugging Face).")
                if setup.isReady {
                    Text("• Already converted to MLX with an 8-bit transformer, so nothing is converted here and nothing extra is needed: \(ModelsView.bytes(kept)) stays on disk.")
                    Text("• About 11 GB of it is the text encoder (UMT5-XXL); it is used for a few seconds per clip and then unloaded from memory.")
                } else {
                    Text("• Needed while setting up: about \(ModelsView.bytes(needed)), because the original and the converted copy exist together for a while.")
                    Text("• Kept afterwards: about \(ModelsView.bytes(kept)). The original is deleted automatically.")
                }
            } else {
                Text("• Checking the size on Hugging Face…").foregroundStyle(.secondary)
            }
            if let free = setup.freeDisk {
                Text("• Free now: \(ModelsView.bytes(free)).")
                    .foregroundStyle(setup.hasRoom ? Color.primary : Color.red)
            }
            if !setup.hasRoom {
                Text("Not enough space. Free some up (Window → Models shows what takes space), then reopen this window.")
                    .foregroundStyle(.red)
            }
            Text("Everything goes to ~/Library/Application Support/StoryStudio. A 4 s clip takes several minutes to animate.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var logView: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(setup.log.enumerated()), id: \.offset) { _, line in Text(line) }
            }
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .defaultScrollAnchor(.bottom)
        .frame(height: 160)
        .background(RoundedRectangle(cornerRadius: 6).fill(.black.opacity(0.25)))
    }

    private func isCurrent(_ index: Int) -> Bool { setup.state == .running(index) }

    private func isDone(_ index: Int) -> Bool {
        switch setup.state {
        case .running(let current): index < current
        case .finished: true
        default: false
        }
    }

    @ViewBuilder
    private func icon(for index: Int) -> some View {
        if isCurrent(index) {
            ProgressView().controlSize(.small)
        } else if isDone(index) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}
