import StoryEngine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(StudioModel.self) private var model
    @State private var showsInspector = true
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var model = model

        NavigationSplitView {
            // Fixed minimum sizes: if a column's minimum followed its content, the split view and
            // SwiftUI could keep resizing each other until AppKit stops the app (update constraints loop).
            SceneListView()
                .frame(minWidth: 340, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                .navigationSplitViewColumnWidth(min: 340, ideal: 400)
        } detail: {
            Group {
                if model.project == nil {
                    RecentProjectsView()
                } else {
                    PreviewPane()
                }
            }
            .frame(minWidth: 560, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
            .clipped()
            .modifier(ApplePictureSheet())
        }
        .inspector(isPresented: $showsInspector) {
            FramingInspector()
                .frame(minWidth: 300, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 520)
        }
        .navigationTitle(model.project?.title ?? "Story Studio")
        .toolbar {
            ToolbarItemGroup {
                Button("New Story from Text…", systemImage: "text.badge.plus") { model.isNewStoryPresented = true }
                    .help("Paste a story: a language model on this Mac splits it into scenes with picture descriptions")
                Button("Open Folder…", systemImage: "folder") { model.isImporterPresented = true }
                Button("Add Scene", systemImage: "plus.rectangle.on.rectangle") {
                    model.addScene(after: model.project?.scenes.firstIndex { $0.id == model.selectedSceneID })
                }
                .disabled(!model.isReady)
                .help("A new scene after the selected one: write its text, then draw a picture for it")
                StoryLookButton()
                Button("Draw Missing Pictures", systemImage: "wand.and.stars") { model.drawMissingPictures() }
                    .disabled(!model.isReady || model.isDrawingAll || model.pictureQueue.isActive || model.placeholderCount == 0)
                    .help(model.placeholderCount == 0
                          ? "Every scene has a picture"
                          : "Draw pictures for \(model.placeholderCount) scene(s) that only have text")
                Button("Save scenes.json", systemImage: "square.and.arrow.down") { model.saveManifest() }
                    .disabled(model.project == nil)
                Button("Export", systemImage: "square.and.arrow.up") { model.export() }
                    .disabled(!model.canExport)
                Button("Framing", systemImage: "crop") { showsInspector.toggle() }
            }
        }
        .fileImporter(isPresented: $model.isImporterPresented, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.open(url) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        }
        .sheet(isPresented: $model.isNewStoryPresented) {
            NewStoryView()
        }
        .sheet(isPresented: $model.isMLXSetupPresented) {
            MLXSetupView()
        }
        .sheet(isPresented: $model.isWanSetupPresented) {
            WanSetupView()
        }
        .alert("Download the video model?", isPresented: Binding(
            get: { model.pendingDownload != nil },
            set: { if !$0 { model.pendingDownload = nil } }
        ), presenting: model.pendingDownload) { confirmation in
            if confirmation.fitsOnDisk {
                Button(confirmation.fitsInMemory ? "Download and Animate" : "Download Anyway") {
                    model.confirmDownload(confirmation)
                }
            }
            Button("Manage Models…") { openWindow(id: "models") }
            Button("Cancel", role: .cancel) {}
        } message: { confirmation in
            Text(DownloadText.message(for: confirmation))
        }
        .alert("Close other apps first?", isPresented: Binding(
            get: { model.pendingMemoryWarning != nil },
            set: { if !$0 { model.pendingMemoryWarning = nil } }
        ), presenting: model.pendingMemoryWarning) { warning in
            Button("Animate Anyway") { model.animateAnyway(warning) }
            Button("Cancel", role: .cancel) {}
        } message: { warning in
            Text("""
                Only \(MemoryInfo.gigabytes(warning.available)) of \(MemoryInfo.gigabytes(MemoryInfo.total)) memory is free right now. \
                The video model needs about 8 GB; with less, the Mac swaps heavily and can freeze or restart. \
                Close browser tabs and other big apps, then press Generate again. \
                If memory runs out anyway, the app stops the animation by itself.
                """)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

enum DownloadText {
    static func message(for c: StudioModel.DownloadConfirmation) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        var lines = ["The first animation downloads \(c.repo): \(f.string(fromByteCount: c.size.bytes)) in \(c.size.files) files."]
        if c.alreadyCached > 0 {
            lines.append("\(f.string(fromByteCount: c.alreadyCached)) is already downloaded; the rest resumes.")
        }
        if let free = c.freeDisk {
            lines.append(c.fitsOnDisk ? "Free disk space: \(f.string(fromByteCount: free))."
                                      : "Not enough disk space: \(f.string(fromByteCount: free)) free, so it can't be downloaded.")
        }
        if !c.fitsInMemory {
            lines.append("This model is bigger than this Mac's memory (\(f.string(fromByteCount: c.memory))), so it will most likely fail or be extremely slow. Pick a smaller model in Settings → Animation → Model repo, or use Grok Imagine.")
        }
        lines.append("Downloaded models are kept for the next animations. See their size or delete them in Window → Models (⇧⌘M).")
        return lines.joined(separator: "\n\n")
    }
}
