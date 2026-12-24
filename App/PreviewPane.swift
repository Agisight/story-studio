import AVKit
import StoryEngine
import SwiftUI

struct PreviewPane: View {
    @Environment(StudioModel.self) private var model
    @State private var playing: ExportResult?
    @State private var showsLanguages = false
    @State private var showsMusic = false
    @State private var showsEmoji = false

    var body: some View {
        @Bindable var model = model

        VStack(spacing: 12) {
            // In a narrow window the buttons keep only their icons.
            ViewThatFits(in: .horizontal) {
                tools.fixedSize()
                tools.labelStyle(.iconOnly)
            }

            ZStack {
                Color.black
                if let image = model.previewImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
                if model.isReady {
                    StickerOverlay()
                    if model.voice.isPresented {
                        PointingLayer()
                    }
                }
            }
            .aspectRatio(model.previewFormat.aspect, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .shadow(radius: 8)
            .overlay(alignment: .top) {
                if model.isReady, model.voice.isPresented {
                    VoiceBar().padding(8)
                }
            }
            // The bar can be dragged over the timeline too.
            .zIndex(1)

            StoryTimelineView()

            Divider()
            // Scrolls sideways in a narrow window instead of forcing the column wider.
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    SettingsBar()
                    ExportBar(playing: $playing)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding()
        .sheet(item: $playing) { result in
            PlayerSheet(url: result.videoURL)
        }
        .sheet(isPresented: $showsLanguages) {
            LanguagesView()
                .environment(model)
        }
    }

    private var tools: some View {
        @Bindable var model = model
        @Bindable var voice = model.voice

        return HStack(spacing: 16) {
            Picker("Format", selection: $model.previewFormat) {
                ForEach(OutputFormat.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 200)

            Picker("Language", selection: $model.previewLanguage) {
                Text(StoryLanguage(code: model.sourceLanguage).name).tag(String?.none)
                ForEach(model.project?.languages ?? [], id: \.self) { code in
                    Text(StoryLanguage(code: code).name).tag(String?.some(code))
                }
            }
            .labelsHidden()
            .frame(width: 140)
            .help("Preview the story in one of its languages")

            Button("Languages…", systemImage: "globe") { showsLanguages = true }
                .disabled(model.project == nil)

            Button(model.project?.music == nil ? "Music…" : "Music ♪", systemImage: "music.note") { showsMusic = true }
                .disabled(model.project == nil)
                .help(model.project?.music.map { "Music: \($0.credit.title) by \($0.credit.author)" }
                      ?? "Music under the whole story, from Freesound and Openverse; it gets quieter under the narration")
                .popover(isPresented: $showsMusic, arrowEdge: .bottom) {
                    SoundPickerView(target: .story, title: "Music for the whole story")
                }

            Button("Emoji…", systemImage: "face.smiling") { showsEmoji = true }
                .disabled(!model.isReady)
                .help("Put an emoji on the scene under the playhead and animate it point by point")
                .popover(isPresented: $showsEmoji, arrowEdge: .bottom) {
                    EmojiPickerView()
                }

            Toggle(isOn: $voice.isPresented) { Label("Voice", systemImage: "mic") }
                .toggleStyle(.button)
                .disabled(!model.isReady)
                .help("Point at something on the preview and say what to change (⌘K)")
        }
    }
}

private struct SettingsBar: View {
    @Environment(StudioModel.self) private var model

    var body: some View {
        @Bindable var model = model

        HStack(spacing: 24) {
            Picker("Transition", selection: $model.settings.transition) {
                ForEach(TransitionStyle.allCases) { Text($0.title).tag($0) }
            }
            .frame(width: 240)

            HStack {
                Text("Length")
                Slider(value: $model.settings.transitionDuration, in: 0.3...1.5, step: 0.1)
                    .frame(width: 100)
                Text(String(format: "%.1f s", model.settings.transitionDuration)).monospacedDigit()
            }

            Picker("FPS", selection: $model.settings.fps) {
                ForEach([24, 25, 30, 60], id: \.self) { Text("\($0)").tag($0) }
            }
            .frame(width: 110)

            Toggle("Subtitles", isOn: $model.settings.burnInSubtitles)
            Toggle(".srt", isOn: $model.settings.writeSRT)
            Toggle("Narration", isOn: $model.settings.narration)
                .help("A system voice reads each scene aloud, in every language; scenes last as long as the voice needs")
        }
    }
}

private struct ExportBar: View {
    @Environment(StudioModel.self) private var model
    @Binding var playing: ExportResult?

    var body: some View {
        HStack(spacing: 16) {
            ForEach(OutputFormat.allCases) { format in
                Toggle(format.title, isOn: Binding(
                    get: { model.formats.contains(format) },
                    set: { isOn in
                        if isOn { model.formats.insert(format) } else { model.formats.remove(format) }
                    }
                ))
            }

            if let progress = model.exportProgress {
                ProgressView(value: progress)
                    .frame(width: 200)
                Text("\(Int(progress * 100))%").monospacedDigit()
                Button("Cancel") { model.cancelExport() }
            } else {
                Button("Export MP4") { model.export() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canExport)
            }

            if model.results.count <= 2 {
                ForEach(model.results) { result in
                    Button("Play \(result.format.title)", systemImage: "play.fill") { playing = result }
                }
            } else if !model.results.isEmpty {
                Menu("Play", systemImage: "play.fill") {
                    ForEach(model.results) { result in
                        Button("\(result.format.title) · \(StoryLanguage(code: result.language ?? model.sourceLanguage).name)") {
                            playing = result
                        }
                    }
                }
                .fixedSize()
            }
            if !model.results.isEmpty {
                Button("Show in Finder", systemImage: "folder") { model.revealResults() }
            }
        }
    }
}

private struct PlayerSheet: View {
    let url: URL
    @State private var player: AVPlayer?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            VideoPlayer(player: player)
                .frame(minWidth: 720, minHeight: 540)
            HStack {
                Text(url.lastPathComponent).foregroundStyle(.secondary)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding()
        .onAppear {
            let player = AVPlayer(url: url)
            self.player = player
            player.play()
        }
        .onDisappear { player?.pause() }
    }
}
