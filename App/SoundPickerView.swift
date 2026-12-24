import AVFoundation
import StoryEngine
import SwiftUI

/// The popover for a scene's sounds (or the story music): what is added, with volume and loop, and a
/// search over Freesound and Openverse that starts from the scene itself and forgives vague words.
struct SoundPickerView: View {
    @Environment(StudioModel.self) private var model
    let target: SoundTarget
    let title: String

    @State private var query = ""
    @State private var kind: SoundKind = .effect
    @State private var outcome = SoundSearchOutcome()
    @State private var isSearching = false
    @State private var player = SoundPreviewPlayer()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            added
            Divider()
            searchBar
            status
            results
            Text("Only sounds free to use in a video: CC0, Public Domain and CC BY. CC BY authors go to the credits file next to the exported videos.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 440, height: 560)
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
                Text("Nothing found. Try one simple English word: rain, steps, wind.")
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
        .help(sounds.isEmpty ? "Add a sound: effects or music from Freesound and Openverse" : "Sounds of this scene")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            SoundPickerView(target: target, title: title)
        }
    }
}
