import AppKit
import StoryEngine
import SwiftUI

/// Runs the mlx-video installer and keeps its progress for the sheet.
@MainActor
@Observable
final class MLXSetup {
    enum State: Equatable {
        case idle
        case running(MLXVideoInstaller.Step)
        case finished(URL)
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var log: [String] = []
    /// The scene whose "Generate" opened the sheet; it is animated right after setup.
    var pendingSceneID: UUID?
    let installer = MLXVideoInstaller()
    @ObservationIgnored private var task: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    var installedCommand: URL? { installer.installedExecutable }

    func start(onFinish: @escaping (URL) -> Void) {
        guard !isRunning else { return }
        log = []
        state = .running(.python)
        let installer = installer
        task = Task {
            do {
                let command = try await installer.install(step: { step in
                    Task { @MainActor [weak self] in
                        // A late update must not undo "finished" or "failed".
                        if self?.isRunning == true { self?.state = .running(step) }
                    }
                }, log: { line in
                    Task { @MainActor [weak self] in self?.append(line) }
                })
                state = .finished(command)
                onFinish(command)
            } catch is CancellationError {
                state = .idle
            } catch {
                if Task.isCancelled { state = .idle } else { state = .failed(error.localizedDescription) }
            }
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func append(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != log.last else { return }
        log.append(trimmed)
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }
}

/// Explains what installing mlx-video does, then does it with live progress.
struct MLXSetupView: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private var setup: MLXSetup { model.mlxSetup }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .font(.largeTitle)
                    .foregroundStyle(.purple)
                VStack(alignment: .leading) {
                    Text("Set up animation on this Mac").font(.title2.bold())
                    Text("mlx-video turns a picture into a short clip with the LTX-2 model. It is free and runs fully on this Mac.")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(MLXVideoInstaller.Step.allCases, id: \.self) { step in
                    StepRow(step: step, state: setup.state)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))

            if setup.log.isEmpty {
                details
            } else {
                logView
            }

            if case .failed(let message) = setup.state {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if case .finished = setup.state {
                Label(setup.pendingSceneID == nil ? "Ready. Press Generate under a picture."
                                                  : "Ready. The animation has started.",
                      systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }

            HStack {
                if setup.installedCommand != nil, !setup.isRunning {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([setup.installer.folder])
                    }
                }
                Spacer()
                if setup.isRunning {
                    Button("Stop") { setup.cancel() }
                } else if case .finished = setup.state {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not now") {
                        setup.pendingSceneID = nil
                        dismiss()
                    }
                    .keyboardShortcut(.cancelAction)
                    Button(installTitle) {
                        setup.start { command in model.mlxSetupFinished(command) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(setup.isRunning)
    }

    private var installTitle: String {
        switch setup.state {
        case .failed: "Try Again"
        default: setup.installedCommand == nil ? "Install" : "Reinstall"
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("What will happen").font(.headline)
            Text("• If Python 3.10–3.13 isn't found, Python 3.12 is installed with Homebrew.")
            Text("• A private Python environment is made in “\(setup.installer.folder.path(percentEncoded: false))”. Nothing else on the Mac changes; delete that folder to remove it all.")
            Text("• mlx-video is downloaded from GitHub (about 1–2 GB with its libraries). This takes a few minutes.")
            Text("• The first animation also downloads the LTX-2 model (several GB) into ~/.cache/huggingface, so it takes longer than the next ones.")
            Text("On a 16 GB Mac keep clips at 512–768 px and 3–4 s, and close heavy apps while it works.")
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var logView: some View {
        // Sticks to the bottom as lines arrive, without a scroll call per line.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(setup.log.enumerated()), id: \.offset) { _, line in
                    Text(line)
                }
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
}

private struct StepRow: View {
    let step: MLXVideoInstaller.Step
    let state: MLXSetup.State

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 18)
            Text(step.title)
                .foregroundStyle(isPending ? .secondary : .primary)
        }
    }

    private var isPending: Bool {
        switch state {
        case .running(let current): step.rawValue > current.rawValue
        case .finished: false
        default: true
        }
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .running(let current) where current == step:
            ProgressView().controlSize(.small)
        case .running(let current) where step.rawValue < current.rawValue:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .finished:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        default:
            Image(systemName: "circle").foregroundStyle(.tertiary)
        }
    }
}
