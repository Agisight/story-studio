import AppKit
import Foundation
import Observation
import SwiftUI

/// Story folders opened before, newest first; kept in UserDefaults.
@MainActor
@Observable
final class RecentProjects {
    struct Item: Identifiable, Hashable {
        let url: URL
        let opened: Date
        var id: URL { url }
        var name: String { url.lastPathComponent }
        /// Parent folder with ~ for the home folder.
        var location: String {
            NSString(string: url.deletingLastPathComponent().path(percentEncoded: false)).abbreviatingWithTildeInPath
        }
    }

    private static let key = "recentProjects"
    static let limit = 10
    private(set) var items: [Item] = []

    init() {
        let stored = UserDefaults.standard.array(forKey: Self.key) as? [[String: Any]] ?? []
        items = stored.compactMap { entry in
            guard let path = entry["path"] as? String else { return nil }
            let url = URL(fileURLWithPath: path, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return Item(url: url, opened: entry["opened"] as? Date ?? .distantPast)
        }
    }

    func add(_ url: URL) {
        let url = url.standardizedFileURL
        items.removeAll { $0.url.standardizedFileURL == url }
        items.insert(Item(url: url, opened: .now), at: 0)
        if items.count > Self.limit { items.removeLast(items.count - Self.limit) }
        save()
    }

    func remove(_ item: Item) {
        items.removeAll { $0 == item }
        save()
    }

    private func save() {
        UserDefaults.standard.set(items.map { ["path": $0.url.path, "opened": $0.opened] }, forKey: Self.key)
    }
}

/// Start screen: recent stories with the latest one selected, so Return opens it.
struct RecentProjectsView: View {
    @Environment(StudioModel.self) private var model
    @State private var selection: URL?
    @FocusState private var listFocused: Bool

    private var recents: [RecentProjects.Item] { model.recents.items }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 6) {
                Image(systemName: "photo.stack").font(.system(size: 40)).foregroundStyle(.secondary)
                Text("Open a story").font(.title2.bold())
                Text("A folder with pictures (01.jpg, 02.jpg…) and the text of each scene (01.txt, 02.txt…, story.txt or scenes.json). You can also drop it here.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 460)
            }

            if !recents.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recent").font(.headline).foregroundStyle(.secondary)
                    List(recents, selection: $selection) { item in
                        row(item).tag(item.url)
                    }
                    .listStyle(.inset)
                    .alternatingRowBackgrounds(.disabled)
                    .focused($listFocused)
                    .contextMenu(forSelectionType: URL.self) { urls in
                        if let item = recents.first(where: { urls.contains($0.url) }) {
                            Button("Open") { model.open(item.url) }
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                            Divider()
                            Button("Remove from Recents") { model.recents.remove(item) }
                        }
                    } primaryAction: { urls in
                        // Return or double-click.
                        if let url = urls.first { model.open(url) }
                    }
                    .frame(height: min(CGFloat(recents.count) * 52 + 12, 330))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .frame(maxWidth: 520)
            }

            HStack {
                Button("New Story from Text…") { model.isNewStoryPresented = true }
                Button("Open Folder…") { model.isImporterPresented = true }
                if let selection {
                    Button("Open “\(selection.lastPathComponent)”") { model.open(selection) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                }
            }
            if !recents.isEmpty {
                Text("↑ ↓ to choose, Return to open").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            selection = selection ?? recents.first?.url
            listFocused = true
        }
    }

    private func row(_ item: RecentProjects.Item) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").font(.title2).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                Text(item.location).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(item.opened, format: .relative(presentation: .named))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }
}
