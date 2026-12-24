import AVFoundation
import StoryEngine
import SwiftUI

/// The popover for a scene's sounds (or the story music): what is added, with volume and loop, a
/// search over Freesound and Openverse that starts from the scene itself and forgives vague words,
/// and, for effects, a button that makes the sound on this Mac from the same words.
struct SoundPickerView: View {
    @Environment(StudioModel.self) private var model
    let target: SoundTarget
    let title: String

    @State private var query = ""
    @State private var kind: SoundKind = .effect
    @State private var outcome = SoundSearchOutcome()
    @State private var isSearching = false
    @State private var player = SoundPreviewPlayer()
    @State private var makeDuration: Double = 5
    @State private var makeError: String?
    @State private var askDownload = false
    @State private var askPayment = false
    @State private var useLyriaHere = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            added
            Divider()
            searchBar
            maker
            status
            results
            Text("Only sounds free to use in a video: CC0, Public Domain and CC BY. CC BY authors go to the credits file next to the exported videos.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 440, height: 600)
        .onAppear {
            if case .story = target { kind = .music }
            if query.isEmpty { query = model.suggestedSoundQuery(for: target) }
        }
        .onDisappear { player.stop() }
        // Typing waits a moment before searching, and a newer query cancels the older one.
        .task(id: SearchKey(query: query, kind: kind)) { await search() }
    }

    private struct SearchKey: Equatable {
        let query: String
        let kind: SoundKind
    }

    // MARK: Added sounds

    @ViewBuilder
    private var added: some View {
        let sounds = model.sounds(for: target)
        if sounds.isEmpty {
            Text(target == .story ? "No music yet: pick one below." : "No sounds yet: pick one below.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 6) {
                ForEach(sounds) { sound in
                    AddedSoundRow(sound: sound, target: target, player: player)
                }
            }
        }
    }

    // MARK: Make a new sound

    /// Where new music comes from: this Mac (free) or Lyria in the cloud (paid, only when turned on in Settings).
    private enum Maker: Hashable {
        case mac, lyria
    }

    private var activeMaker: Maker {
        kind == .music && model.soundPreferences.useLyria && useLyriaHere ? .lyria : .mac
    }

    private var maker: some View {
        let generator = model.soundGenerator
        let prompt = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lyria = model.soundPreferences.lyriaModel
        let onDisk = generator.isDownloaded(kind)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    switch activeMaker {
                    case .lyria: askPayment = true
                    case .mac: if onDisk { make() } else { askDownload = true }
                    }
                } label: {
                    Label(makeTitle(onDisk: onDisk, lyria: lyria), systemImage: "waveform.badge.plus")
                }
                .disabled(prompt.isEmpty || generator.isBusy)
                .help(activeMaker == .lyria
                      ? "Lyria (Google) makes music from the words in the search field; \(lyria.priceText) from your Gemini API key"
                      : "Stable Audio 3 makes new \(kind == .music ? "music" : "sound") from the words in the search field, on this Mac")
                if activeMaker == .mac {
                    Picker("Length", selection: $makeDuration) {
                        ForEach(GeneratedSound.durations(for: kind), id: \.self) { Text("\(Int($0)) s").tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 70)
                    .disabled(generator.isBusy)
                }
                if kind == .music, model.soundPreferences.useLyria {
                    Picker("Maker", selection: $useLyriaHere) {
                        Text("Mac").tag(false)
                        Text("Lyria").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 110)
                    .disabled(generator.isBusy)
                }
                makerStatus(generator.phase)
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            if let makeError {
                Label(makeError, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: kind, initial: true) { _, newKind in
            let lengths = GeneratedSound.durations(for: newKind)
            if !lengths.contains(makeDuration) { makeDuration = newKind == .music ? 30 : 5 }
        }
        .confirmationDialog(kind == .music ? "Download the music model?" : "Download the sound model?",
                            isPresented: $askDownload) {
            Button("Download 3.5 GB and make the \(kind == .music ? "music" : "sound")") { make() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
                \(GeneratedSound.modelName) \(kind == .music ? "Music" : "SFX") (Stability AI) is downloaded once from \
                Hugging Face into ~/.cache/huggingface and then works without the internet. Its Community License \
                is free for people and companies under 1 million dollars of yearly revenue; what you make is yours.
                """)
        }
        .confirmationDialog("Make music with Lyria for \(lyria.priceText)?", isPresented: $askPayment) {
            Button("Make the \(lyria.title.lowercased()) for \(lyria.priceText)") { makeWithLyria() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
                Google charges \(lyria.priceText) per track to your Gemini API key (no free tier). \
                The words in the search field go to Google; the music comes back with an inaudible SynthID watermark.
                """)
        }
    }

    private func makeTitle(onDisk: Bool, lyria: LyriaMusic.Model) -> String {
        switch activeMaker {
        case .lyria: "Make with Lyria · \(lyria.priceText)"
        case .mac:
            onDisk ? (kind == .music ? "Make this music" : "Make this sound") : "Make on this Mac…"
        }
    }

    @ViewBuilder
    private func makerStatus(_ phase: SoundGenerator.Phase) -> some View {
        switch phase {
        case .idle:
            EmptyView()
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 60)
            Text("Downloading \(Int(fraction * 100))%").font(.caption).foregroundStyle(.secondary)
        case .loading:
            ProgressView().controlSize(.small)
            Text("Loading the model…").font(.caption).foregroundStyle(.secondary)
        case .generating:
            ProgressView().controlSize(.small)
            Text("Making…").font(.caption).foregroundStyle(.secondary)
        case .cloud:
            ProgressView().controlSize(.small)
            Text("Lyria is composing…").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func make() {
        makeError = nil
        let prompt = query
        let duration = makeDuration
        let soundKind = self.kind
        Task {
            makeError = await model.generateSound(prompt, duration: duration, kind: soundKind, for: target)
        }
    }

    private func makeWithLyria() {
        makeError = nil
        let prompt = query
        Task {
            makeError = await model.generateLyriaMusic(prompt, for: target)
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("rain on a window, door creak, birds", text: $query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { Task { await search(immediately: true) } }
            Picker("Kind", selection: $kind) {
                ForEach(SoundKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 130)
        }
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 6) {
            if isSearching {
                ProgressView().controlSize(.small)
                Text("Searching…")
            } else if let used = outcome.usedQuery {
                Image(systemName: "sparkle.magnifyingglass")
                Text("Nothing for the whole phrase, so showing “\(used)”.")
            } else if outcome.results.isEmpty, !query.trimmingCharacters(in: .whitespaces).isEmpty, outcome.notes.isEmpty {
                Text(kind == .effect
                     ? "Nothing found. Try one simple English word (rain, steps, wind), or make this sound above."
                     : "Nothing found. Try one simple English word (piano, calm), or make this music above. Rain or wind are in Effects.")
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        ForEach(outcome.notes, id: \.self) { note in
            Label(note, systemImage: "info.circle")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var results: some View {
        List(outcome.results) { result in
            SoundResultRow(result: result, player: player,
                           isAdded: model.sounds(for: target).contains { $0.credit == result.credit },
                           isDownloading: model.soundDownloads.contains(result.id)) {
                model.addSound(result, kind: kind, to: target)
            }
        }
        .listStyle(.plain)
        .frame(maxHeight: .infinity)
    }

    private func search(immediately: Bool = false) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            outcome = SoundSearchOutcome()
            isSearching = false
            return
        }
        if !immediately {
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
        }
        isSearching = true
        let found = await model.searchSounds(text, kind: kind)
        // A newer search has started meanwhile and will show its own results.
        guard !Task.isCancelled else { return }
        outcome = found
        isSearching = false
    }
}

/// An added sound: listen, volume, loop, start delay, remove.
private struct AddedSoundRow: View {
    @Environment(StudioModel.self) private var model
    let sound: SceneSound
    let target: SoundTarget
    let player: SoundPreviewPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                PlayButton(id: sound.id.uuidString, url: sound.fileURL, player: player)
                VStack(alignment: .leading, spacing: 1) {
                    Text(sound.credit.title).lineLimit(1)
                    Text("\(sound.credit.author) · \(sound.credit.source)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                LicenseBadge(license: sound.credit.license)
                Button("Remove", systemImage: "xmark.circle.fill") { model.removeSound(sound.id, from: target) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                Slider(value: Binding(get: { sound.volume },
                                      set: { model.setSoundVolume($0, id: sound.id, target: target) }), in: 0...1)
                    .controlSize(.small)
                Toggle(isOn: Binding(get: { sound.loops },
                                     set: { model.setSoundLoops($0, id: sound.id, target: target) })) {
                    Image(systemName: "repeat")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help(target == .story ? "Music always repeats to the end of the story"
                                       : "Repeat until the scene ends (rain, wind, crowd)")
                .disabled(target == .story)
                if target != .story {
                    Stepper(value: Binding(get: { sound.delay },
                                           set: { model.setSoundDelay($0, id: sound.id, target: target) }),
                            in: 0...30, step: 0.5) {
                        Text(String(format: "+%.1f s", sound.delay)).monospacedDigit()
                    }
                    .controlSize(.small)
                    .help("Start this long after the scene begins")
                }
            }
            .font(.caption)
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5)))
    }
}

/// A search hit: listen, who made it, how long, licence, Add.
private struct SoundResultRow: View {
    let result: SoundResult
    let player: SoundPreviewPlayer
    let isAdded: Bool
    let isDownloading: Bool
    let add: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            PlayButton(id: result.id, url: result.audioURL, player: player)
            VStack(alignment: .leading, spacing: 1) {
                Text(result.credit.title).lineLimit(1)
                Text([result.credit.author, Self.clock(result.duration), result.credit.source]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            LicenseBadge(license: result.credit.license)
            if isDownloading {
                ProgressView().controlSize(.small).frame(width: 44)
            } else if isAdded {
                Image(systemName: "checkmark").foregroundStyle(.green).frame(width: 44)
            } else {
                Button("Add", action: add).controlSize(.small).frame(width: 44)
            }
        }
        .help(result.credit.line)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds > 0 else { return "" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct LicenseBadge: View {
    let license: SoundLicense

    var body: some View {
        Text(license.badge)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Capsule().fill(license.needsAttribution ? Color.orange.opacity(0.18) : Color.green.opacity(0.18)))
            .help(license.needsAttribution
                  ? "\(license.name): free to use, the author is credited in the credits file"
                  : "\(license.name): free to use, no credit needed")
    }
}

private struct PlayButton: View {
    let id: String
    let url: URL
    let player: SoundPreviewPlayer

    var body: some View {
        let playing = player.playingID == id
        Button(playing ? "Stop" : "Listen", systemImage: playing ? "stop.circle.fill" : "play.circle.fill") {
            playing ? player.stop() : player.play(url, id: id)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.title3)
        .foregroundStyle(playing ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
    }
}

/// Plays one sound at a time: a search hit streamed from the library, or a downloaded file.
@MainActor
@Observable
final class SoundPreviewPlayer {
    private(set) var playingID: String?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    func play(_ url: URL, id: String) {
        stop()
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        self.player = player
        playingID = id
        player.play()
    }

    func stop() {
        player?.pause()
        player = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        playingID = nil
    }
}

/// The speaker button and the added sounds' names, in a scene row; both open the picker.
struct SceneSoundButton: View {
    let target: SoundTarget
    let title: String
    let sounds: [SceneSound]
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: sounds.isEmpty ? "speaker.plus" : "speaker.wave.2.fill")
                if let first = sounds.first {
                    Text(sounds.count > 1 ? "\(first.credit.title) +\(sounds.count - 1)" : first.credit.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 140, alignment: .leading)
                }
            }
        }
        .buttonStyle(.borderless)
        .help(sounds.isEmpty ? "Add a sound: effects or music from Freesound and Openverse, or make one on this Mac"
                             : "Sounds of this scene")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            SoundPickerView(target: target, title: title)
        }
    }
}
