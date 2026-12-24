import AppKit
import StoryEngine
import SwiftUI

/// Everything big the app keeps on disk: downloaded AI models and the mlx-video tools.
struct StoredModel: Identifiable, Hashable {
    enum Kind { case huggingFace, tools, coreML }

    let url: URL
    let name: String
    let kind: Kind
    var bytes: Int64
    /// A download that was stopped before it finished.
    var isPartial: Bool
    var modified: Date?

    var id: URL { url }

    var subtitle: String {
        switch kind {
        case .huggingFace: isPartial ? "Partly downloaded" : "Downloaded model"
        case .tools: name == "Animation tools" ? "mlx-video and its Python libraries"
            : isPartial ? "Unfinished setup, safe to delete" : "Converted video model"
        case .coreML: "Core ML Stable Diffusion model"
        }
    }
}

@MainActor
@Observable
final class ModelStore {
    private(set) var models: [StoredModel] = []
    private(set) var isScanning = false
    private(set) var freeDisk: Int64?
    var errorMessage: String?

    var total: Int64 { models.reduce(0) { $0 + $1.bytes } }

    func scan(coreMLFolder: String?) {
        guard !isScanning else { return }
        isScanning = true
        Task {
            let found = await Task.detached(priority: .utility) {
                Self.find(coreMLFolder: coreMLFolder)
            }.value
            models = found
            freeDisk = (try? FileManager.default.homeDirectoryForCurrentUser
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
                .volumeAvailableCapacityForImportantUsage
            isScanning = false
        }
    }

    /// Moves to the Trash, so a mistake can still be undone from Finder.
    func delete(_ model: StoredModel) {
        do {
            try FileManager.default.trashItem(at: model.url, resultingItemURL: nil)
            withAnimation(.smooth) { models.removeAll { $0.id == model.id } }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    nonisolated private static func find(coreMLFolder: String?) -> [StoredModel] {
        let fm = FileManager.default
        var result: [StoredModel] = []

        let hub = DownloadMeter.cacheFolder
        let folders = (try? fm.contentsOfDirectory(at: hub, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix("models--") {
            let repo = folder.lastPathComponent.dropFirst("models--".count).replacingOccurrences(of: "--", with: "/")
            let (bytes, partial) = measure(folder)
            result.append(StoredModel(url: folder, name: repo, kind: .huggingFace, bytes: bytes,
                                      isPartial: partial, modified: modified(folder)))
        }

        let converted = WanModelInstaller.defaultRoot
        for folder in (try? fm.contentsOfDirectory(at: converted, includingPropertiesForKeys: nil)) ?? [] {
            let (bytes, _) = measure(folder)
            result.append(StoredModel(url: folder, name: folder.lastPathComponent, kind: .tools, bytes: bytes,
                                      isPartial: folder.lastPathComponent.hasSuffix("-original"), modified: modified(folder)))
        }

        let tools = MLXVideoInstaller.defaultFolder
        if fm.fileExists(atPath: tools.path) {
            result.append(StoredModel(url: tools, name: "Animation tools", kind: .tools,
                                      bytes: measure(tools).bytes, isPartial: false, modified: modified(tools)))
        }

        if let coreMLFolder, !coreMLFolder.isEmpty {
            // The setting points at …/<model>/original/compiled; the whole model folder is two levels up.
            var url = URL(fileURLWithPath: NSString(string: coreMLFolder).expandingTildeInPath)
            if url.lastPathComponent == "compiled" { url = url.deletingLastPathComponent().deletingLastPathComponent() }
            if fm.fileExists(atPath: url.path) {
                result.append(StoredModel(url: url, name: url.lastPathComponent, kind: .coreML,
                                          bytes: measure(url).bytes, isPartial: false, modified: modified(url)))
            }
        }
        return result.sorted { $0.bytes > $1.bytes }
    }

    /// Real files only (Hugging Face snapshots are symlinks to blobs), plus whether any blob is unfinished.
    nonisolated private static func measure(_ folder: URL) -> (bytes: Int64, partial: Bool) {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return (0, false) }
        var total: Int64 = 0
        var partial = false
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            if url.pathExtension == "incomplete" { partial = true }
        }
        return (total, partial)
    }

    nonisolated private static func modified(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
}

/// "Models" window: what is downloaded, how much each weighs, delete what isn't needed.
struct ModelsView: View {
    @Environment(StudioModel.self) private var model
    @State private var pendingDelete: StoredModel?

    private var store: ModelStore { model.modelStore }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding()
            Divider()
            if store.models.isEmpty {
                ContentUnavailableView(store.isScanning ? "Looking…" : "Nothing downloaded",
                                       systemImage: "externaldrive",
                                       description: Text("Models appear here after the first animation or picture is generated."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(store.models) { item in
                    ModelRow(item: item, isInUse: isInUse(item)) {
                        pendingDelete = item
                    }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 360)
        .task { store.scan(coreMLFolder: model.animation.sdResources) }
        .confirmationDialog("Move “\(pendingDelete?.name ?? "")” to the Trash?",
                            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            presenting: pendingDelete) { item in
            Button("Move to Trash (\(Self.bytes(item.bytes)))", role: .destructive) { store.delete(item) }
        } message: { item in
            Text(item.kind == .tools
                 ? "Animation on this Mac stops working until you install it again in Settings → Animation."
                 : "It will be downloaded again the next time it is needed. Empty the Trash to get the space back.")
        }
        .alert("Couldn't delete", isPresented: Binding(get: { store.errorMessage != nil },
                                                       set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Models on this Mac").font(.title2.bold())
                Text("\(Self.bytes(store.total)) used" + (store.freeDisk.map { " · \(Self.bytes($0)) free on disk" } ?? ""))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer()
            if store.isScanning { ProgressView().controlSize(.small) }
            Button("Refresh", systemImage: "arrow.clockwise") { store.scan(coreMLFolder: model.animation.sdResources) }
                .disabled(store.isScanning)
            Button("Open Cache Folder", systemImage: "folder") {
                NSWorkspace.shared.open(DownloadMeter.cacheFolder)
            }
        }
    }

    private func isInUse(_ item: StoredModel) -> Bool {
        item.kind == .huggingFace && model.generationStatus.values.contains { $0.phase <= .loading && $0.phase != .starting }
            && item.name == model.animation.effectiveModelRepo
    }

    static func bytes(_ count: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: count)
    }
}

private struct ModelRow: View {
    let item: StoredModel
    let isInUse: Bool
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(item.isPartial ? .orange : .accentColor)
                .frame(width: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                HStack(spacing: 6) {
                    Text(item.subtitle)
                    if let modified = item.modified {
                        Text("· \(modified.formatted(date: .abbreviated, time: .omitted))")
                    }
                }
                .font(.caption)
                .foregroundStyle(item.isPartial ? .orange : .secondary)
            }
            Spacer()
            Text(ModelsView.bytes(item.bytes))
                .font(.body.monospacedDigit())
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Show in Finder")
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .disabled(isInUse)
            .help(isInUse ? "In use by a running animation" : "Move to the Trash")
        }
        .padding(.vertical, 4)
    }

    private var icon: String {
        switch item.kind {
        case .huggingFace: item.isPartial ? "arrow.down.circle.dotted" : "cube.box"
        case .tools: "wrench.and.screwdriver"
        case .coreML: "paintbrush"
        }
    }
}
