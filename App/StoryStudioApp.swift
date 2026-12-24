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
            CommandMenu("Voice") {
                VoiceMenu(voice: model.voice, isReady: model.isReady)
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

/// The Voice menu: speaking, undoing what voice changed, and the live conversation when it's switched on.
private struct VoiceMenu: View {
    @Bindable var voice: VoiceControl
    let isReady: Bool

    var body: some View {
        Button(voice.phase == .listening ? "Done Speaking" : "Speak") { voice.talk() }
            .keyboardShortcut("k")
            .disabled(!isReady)
        Toggle("Show Voice Bar", isOn: $voice.isPresented)
            .disabled(!isReady)
        Divider()
        Button(voice.undoTitle.map { "Undo “\($0)”" } ?? "Undo Voice Edit") { voice.undo() }
            .keyboardShortcut("z", modifiers: [.command, .option])
            .disabled(voice.undoTitle == nil)
        Button(voice.redoTitle.map { "Redo “\($0)”" } ?? "Redo Voice Edit") { voice.redo() }
            .keyboardShortcut("z", modifiers: [.command, .option, .shift])
            .disabled(voice.redoTitle == nil)
        if voice.preferences.isLiveOffered {
            Divider()
            Button(voice.isLive ? "End Live Conversation" : "Start Live Conversation") {
                voice.isLive ? voice.cancel() : voice.startLive()
            }
            .disabled(!isReady)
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

        Point at something and say what to change: speech is recognized on this Mac, and Gemma 4 \
        edits here too. ChatGPT, Gemini and a live conversation are options in Settings → Voice.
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
