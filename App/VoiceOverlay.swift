import StoryEngine
import SwiftUI

/// The layer over the preview for showing what "this" is: click an object or an emoji, or draw a frame around something.
struct PointingLayer: View {
    @Environment(StudioModel.self) private var model
    /// The frame being drawn, in points.
    @State private var drawn: CGRect?

    var body: some View {
        let voice = model.voice
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if voice.isPointing {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(pointing(in: size))
                        .pointerStyle(.rectSelection)
                }
                if let drawn {
                    outline(drawn, title: nil)
                } else if !model.isPlaying, let place = voice.highlight {
                    let rect = CGRect(x: place.minX * size.width, y: (1 - place.maxY) * size.height,
                                      width: place.width * size.width, height: place.height * size.height)
                    if rect.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                            .padding(6)
                            .background(.regularMaterial, in: Circle())
                            .position(x: rect.minX, y: rect.minY)
                            .opacity(voice.isFinding ? 1 : 0)
                    } else if let part = voice.highlightOutline {
                        // The part itself, traced; the name sits at the corner of its bounds.
                        let picture = CGRect(x: part.picture.minX * size.width, y: (1 - part.picture.maxY) * size.height,
                                             width: part.picture.width * size.width, height: part.picture.height * size.height)
                        Image(decorative: part.image, scale: 1)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: picture.width, height: picture.height)
                            .position(x: picture.midX, y: picture.midY)
                            .shadow(color: .black.opacity(0.5), radius: 1.5)
                            .allowsHitTesting(false)
                        if let title = voice.selectionTitle {
                            label(title)
                                .position(x: min(max(rect.minX + 40, 40), size.width - 40), y: max(rect.minY - 12, 12))
                                .allowsHitTesting(false)
                        }
                    } else {
                        outline(rect, title: voice.selectionTitle)
                    }
                }
            }
        }
        .clipped()
    }

    private func outline(_ rect: CGRect, title: String?) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .strokeBorder(.yellow, lineWidth: 2)
            .shadow(color: .black.opacity(0.6), radius: 2)
            .overlay(alignment: .topLeading) {
                if let title { label(title).padding(5) }
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }

    private func label(_ title: String) -> some View {
        Text(title)
            .font(.caption.bold())
            .foregroundStyle(.black)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.yellow, in: Capsule())
            .fixedSize()
    }

    private func pointing(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                let isDrawing = hypot(drag.translation.width, drag.translation.height) > 6
                drawn = isDrawing ? Self.rect(from: drag.startLocation, to: drag.location, in: size) : nil
            }
            .onEnded { drag in
                guard size.width > 0, size.height > 0 else { return }
                if let drawn, drawn.width > 6, drawn.height > 6 {
                    model.voice.circle(CGRect(x: drawn.minX / size.width, y: 1 - drawn.maxY / size.height,
                                              width: drawn.width / size.width, height: drawn.height / size.height))
                } else {
                    model.voice.point(at: CGPoint(x: drag.startLocation.x / size.width, y: 1 - drag.startLocation.y / size.height))
                }
                drawn = nil
            }
    }

    private static func rect(from a: CGPoint, to b: CGPoint, in size: CGSize) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            .intersection(CGRect(origin: .zero, size: size))
    }
}

/// The floating bar: microphone, the request, the agent's answer and Undo. Drag it aside when it covers something.
struct VoiceBar: View {
    @Environment(StudioModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingsTab.key) private var settingsTab = SettingsTab.pictures
    @State private var typed = ""
    @State private var languages: [Locale] = []
    @State private var place = CGSize.zero
    @GestureState private var move = CGSize.zero

    private var voice: VoiceControl { model.voice }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                microphone
                words
                if voice.isLive {
                    Button("End", systemImage: "phone.down.fill") { voice.cancel() }
                        .tint(.red)
                        .help("End the live conversation")
                } else if voice.preferences.isLiveOffered {
                    Button("Live", systemImage: "waveform") { voice.startLive() }
                        .disabled(voice.isBusy)
                        .help("Talk freely with \(voice.preferences.liveProvider.title): \(LiveProvider.price(of: voice.preferences.liveModel))")
                }
                Button("Undo", systemImage: "arrow.uturn.backward") { voice.undo() }
                    .labelStyle(.iconOnly)
                    .disabled(voice.undoTitle == nil)
                    .help(voice.undoTitle.map { "Undo “\($0)”" } ?? "Nothing to undo")
                Button("Close", systemImage: "xmark") { voice.isPresented = false }
                    .labelStyle(.iconOnly)
                    .keyboardShortcut(.cancelAction)
            }
            // While the story plays, the picture matters more.
            if !model.isPlaying {
                options
                answer
            }
        }
        .padding(10)
        .frame(width: 540)
        .background {
            RoundedRectangle(cornerRadius: 16)
                .fill(.regularMaterial)
                .shadow(radius: 10)
                .gesture(DragGesture(coordinateSpace: .global)
                    .updating($move) { drag, move, _ in move = drag.translation }
                    .onEnded { drag in
                        place.width += drag.translation.width
                        place.height += drag.translation.height
                    })
        }
        .offset(x: place.width + move.width, y: place.height + move.height)
        .task {
            if #available(macOS 26.0, *), languages.isEmpty { languages = await Dictation.languages() }
        }
    }

    private var microphone: some View {
        Button { voice.talk() } label: {
            Image(systemName: isListening ? "stop.fill" : voice.isBusy && !voice.isLive ? "xmark" : "mic.fill")
                .font(.title3)
                .frame(width: 38, height: 38)
                .foregroundStyle(.white)
                .background(isListening || voice.isLive ? Color.red : Color.accentColor, in: Circle())
                .background {
                    Circle()
                        .fill(Color.red.opacity(0.3))
                        .scaleEffect(1 + CGFloat(voice.level) * 0.6)
                        .animation(.easeOut(duration: 0.1), value: voice.level)
                }
        }
        .buttonStyle(.plain)
        .help(voice.isLive ? "Interrupt the agent" : isListening ? "Done speaking" : "Speak (⌘K)")
    }

    private var isListening: Bool { voice.phase == .listening }

    @ViewBuilder private var words: some View {
        switch voice.phase {
        case .idle, .live:
            VStack(alignment: .leading, spacing: 2) {
                if case .live(let status) = voice.phase {
                    HStack(spacing: 6) {
                        Text(title(of: status))
                        if let since = voice.liveSince { Text(since, style: .timer).monospacedDigit() }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                // The last request stays visible here instead of taking a line of its own.
                TextField("Say or type what to change", text: $typed,
                          prompt: Text(voice.heard.isEmpty ? "Say or type what to change" : "“\(voice.heard)”"))
                    .textFieldStyle(.roundedBorder)
                    .help(voice.heard)
                    .onSubmit {
                        voice.submit(typed)
                        typed = ""
                    }
            }
        case .listening:
            Text(voice.heard.isEmpty ? "Listening…" : voice.heard)
                .foregroundStyle(voice.heard.isEmpty ? .secondary : .primary)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .preparing(let status), .working(let status):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    if !voice.heard.isEmpty { Text("“\(voice.heard)”").lineLimit(1) }
                    Text(status).foregroundStyle(.secondary).monospacedDigit().lineLimit(voice.heard.isEmpty ? 2 : 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func title(of status: VoiceControl.LiveStatus) -> String {
        switch status {
        case .connecting: "Connecting…"
        case .listening: "Listening"
        case .speaking: "Speaking"
        }
    }

    /// What "this" is, who the agent is and which language is spoken.
    private var options: some View {
        @Bindable var voice = model.voice
        @Bindable var preferences = model.voice.preferences

        return HStack(spacing: 10) {
            Toggle(isOn: $voice.isPointing) { Label("Point", systemImage: "cursorarrow.rays") }
                .toggleStyle(.button)
                .help("On: click a part of the picture (a cloak, a bag) or an emoji, or draw a frame around something, and say “this”. Click the part again for the whole figure; Shift-click adds another part. Off: move emoji by hand.")
            if let title = voice.selectionTitle {
                Button { voice.clearSelection() } label: {
                    Label(title, systemImage: "xmark.circle.fill")
                }
                .help("Forget what was pointed at")
            }
            Spacer(minLength: 0)

            Menu(voice.isLive ? preferences.liveProvider.title : preferences.agent.badge) {
                Picker("Agent", selection: $preferences.agent) {
                    ForEach(VoiceAgentKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                if preferences.agent == .chatGPT {
                    Link("Manage ChatGPT Usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                }
                Button("Voice Settings…", action: showSettings)
            }
            .disabled(voice.isBusy)
            .fixedSize()

            if !languages.isEmpty, !voice.isLive {
                Menu(languageCode) {
                    Picker("I speak", selection: $preferences.speechLocale) {
                        Text("Same as the Mac").tag("")
                        ForEach(languages, id: \.identifier) { locale in
                            Text(Locale(identifier: "en").localizedString(forIdentifier: locale.identifier) ?? locale.identifier)
                                .tag(locale.identifier)
                        }
                    }
                    .pickerStyle(.inline)
                }
                .disabled(voice.isBusy)
                .fixedSize()
                .help("The language you speak")
            }
        }
        .controlSize(.small)
    }

    private var languageCode: String {
        // The language dictation will really use: the first wanted one it knows, as in Dictation.locale(for:).
        let wanted = voice.preferences.speechLocales
        let locale = wanted.first { locale in
            languages.contains { $0.language.languageCode == locale.language.languageCode }
        } ?? wanted.first ?? .current
        return (locale.language.languageCode?.identifier ?? "?").uppercased()
    }

    @ViewBuilder private var answer: some View {
        if voice.waitingForDownload != nil {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(StoryWriter.modelName) isn't on this Mac yet. It downloads once, about 4 GB, and then works offline.")
                HStack {
                    Button("Download") { voice.downloadModel() }
                        .buttonStyle(.borderedProminent)
                    Button("Use Another Agent…", action: showSettings)
                }
            }
            .font(.callout)
        }
        if !voice.reply.isEmpty {
            Text(voice.reply).lineLimit(3).textSelection(.enabled).help(voice.reply)
        }
        if !voice.changes.isEmpty {
            let changes = voice.changes.joined(separator: " · ")
            Label(changes, systemImage: "checkmark")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(changes)
        }
        ForEach(Array(voice.problems.enumerated()), id: \.offset) { _, problem in
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
    }

    private func showSettings() {
        settingsTab = .voice
        openSettings()
    }
}
