import AppKit
import SwiftUI

@main
struct StoryStudioApp: App {
    @State private var model = StudioModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(model)
                .frame(minWidth: 1300, minHeight: 760)
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Story Studio") { AboutPanel.show() }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Story from Text…") { model.isNewStoryPresented = true }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .newItem) {
                Button("Open Story Folder…") { model.isImporterPresented = true }
                    .keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(Array(model.recents.items.enumerated()), id: \.element.id) { index, item in
                        let button = Button(item.name) { model.open(item.url) }
                        if index == 0 {
                            button.keyboardShortcut("o", modifiers: [.command, .shift])
                        } else {
                            button
                        }
                    }
                }
                .disabled(model.recents.items.isEmpty)
            }
            CommandGroup(after: .windowList) {
                ModelsMenuButton()
            }
        }

        Window("Models", id: "models") {
            ModelsView()
                .environment(model)
        }
        .defaultSize(width: 640, height: 420)

        Settings {
            AnimationSettingsView()
                .environment(model)
        }
    }
}

/// Window → Models… (⇧⌘M)
private struct ModelsMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Models…") { openWindow(id: "models") }
            .keyboardShortcut("m", modifiers: [.command, .shift])
    }
}

/// Story Studio → About: what the app does and what runs it.
enum AboutPanel {
    static let text = """
        Turns a folder of pictures and text into a story video: subtitles, camera moves \
        that follow what Vision sees, transitions, and 16:9 and 9:16 exports.

        Pictures are drawn with Image Playground or Stable Diffusion on Core ML. Scenes come alive \
        as a Living picture (Vision cut-out, no AI model) or as a clip from Wan2.2 or LTX-2 \
        on this Mac through MLX, or from Veo and Grok in the cloud.
        """

    static func show() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph,
        ])
        NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits])
        NSApplication.shared.activate()
    }
}
