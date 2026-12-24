import AppKit
import ImagePlayground
import Observation
import StoryEngine

/// Voice editing: hears a request (or reads a typed one), has the chosen agent turn it into edits,
/// makes them in the story and can take each request back.
@MainActor
@Observable
final class VoiceControl {
    enum Phase: Equatable {
        case idle
        /// Getting ready to listen: a permission, a language to download.
        case preparing(String)
        case listening
        case working(String)
        case live(LiveStatus)
    }

    enum LiveStatus: Equatable {
        case connecting
        case listening
        case speaking
    }

    /// Everything one request changed; it's taken back together.
    private struct Edit {
        var title: String
        var steps: [StoryEditStep] = []
        /// Pictures from Apple's window that belong to one request ("draw the whole story").
        var batch: UUID?
    }

    let preferences = VoicePreferences()
    let chatGPT = ChatGPTAccount()

    /// The bar over the preview is shown.
    var isPresented = false { didSet { if !isPresented { cancel() } } }
    /// Clicks on the preview point at things; otherwise they edit emoji by hand, as usual.
    var isPointing = true
    private(set) var phase = Phase.idle
    /// What the user said, while they say it and until the next request.
    private(set) var heard = ""
    private(set) var reply = ""
    /// What was really changed, whatever the agent says.
    private(set) var changes: [String] = []
    private(set) var problems: [String] = []
    /// How loud the microphone hears the user, 0…1.
    private(set) var level: Float = 0
    /// A request that waits for the first download of the local model.
    private(set) var waitingForDownload: String?
    private(set) var liveSince: Date?
    private(set) var selection: EditSelection?
    private(set) var isFinding = false
    /// The selected part drawn for the preview.
    private(set) var selectionOverlay: CGImage?
    private var edits: [Edit] = []
    private var undone: [Edit] = []

    @ObservationIgnored private unowned let model: StudioModel
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var finding: Task<Void, Never>?
    @ObservationIgnored private var finishListening: (() async -> Void)?
    @ObservationIgnored private var live: LiveSession?
    @ObservationIgnored private var lastLiveActivity = Date()
    @ObservationIgnored private var isLiveTurnOver = true
    @ObservationIgnored private let finder = ObjectFinder()
    @ObservationIgnored private var names = EmojiNames()
    /// The last requests and answers, so "even bigger" makes sense.
    @ObservationIgnored private var history: [String] = []

    init(model: StudioModel) {
        self.model = model
    }

    var isBusy: Bool { phase != .idle }
    var isLive: Bool { if case .live = phase { true } else { false } }

    /// Another story was opened: what was pointed at and said belongs to the old one.
    func storyChanged() {
        cancel()
        selection = nil
        clearWords()
        edits = []
        undone = []
        history = []
    }

    private func clearWords() {
        heard = ""
        reply = ""
        changes = []
        problems = []
    }

    // MARK: Listening

    /// The microphone button and ⌘K: starts listening, ends the phrase early, or stops what is going on.
    func talk() {
        isPresented = true
        switch phase {
        case .idle: listen()
        case .listening: Task { await finishListening?() }
        case .preparing, .working: cancel()
        case .live: live?.stopSpeaking()
        }
    }

    /// Stops listening, thinking or a live conversation. Edits already made stay.
    func cancel() {
        task?.cancel()
        task = nil
        waitingForDownload = nil
        rest()
    }

    private func rest() {
        phase = .idle
        level = 0
        finishListening = nil
        live = nil
        liveSince = nil
    }

    func submit(_ text: String) {
        let phrase = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        if isLive {
            clearWords()
            heard = phrase
            isLiveTurnOver = false
            lastLiveActivity = Date()
            Task {
                do { try await live?.type(phrase) } catch { problems = [error.localizedDescription] }
            }
        } else {
            start { try await $0.carryOut(phrase) }
        }
    }

    /// One thing at a time: a new request replaces the one before it.
    private func start(_ work: @escaping @MainActor (VoiceControl) async throws -> Void) {
        cancel()
        clearWords()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await work(self)
            } catch {
                // A cancelled request must not touch the one that replaced it.
                guard !Task.isCancelled else { return }
                if !(error is CancellationError) { self.problems.append(error.localizedDescription) }
            }
            guard !Task.isCancelled else { return }
            self.rest()
        }
    }

    private func listen() {
        // "This" is what is on screen now, so the playhead holds still.
        model.stop()
        start { voice in
            guard #available(macOS 26.0, *) else {
                voice.problems = ["Speech recognition needs macOS 26. You can type the request instead."]
                return
            }
            voice.phase = .preparing("Getting ready…")
            try await Microphone.requestAccess()
            guard let locale = await Dictation.locale(for: voice.preferences.speechLocales) else {
                throw Dictation.Failure.unsupportedLanguage
            }
            let dictation = Dictation()
            voice.finishListening = { await dictation.finish() }
            let phrase = try await withTaskCancellationHandler {
                try await dictation.listen(in: locale, hints: voice.hints) { status in
                    voice.phase = .preparing(status)
                } onLevel: { level in
                    if voice.phase == .listening { voice.level = level }
                } onText: { text in
                    voice.phase = .listening
                    voice.heard = text
                }
            } onCancel: {
                Task { await dictation.cancel() }
            }
            try Task.checkCancellation()
            guard !phrase.isEmpty else {
                voice.problems = ["Nothing was heard. Press the microphone and speak, or type the request."]
                return
            }
            try await voice.carryOut(phrase)
        }
    }

    /// Words dictation should expect: what was pointed at and the names in the story.
    private var hints: [String] {
        let words = (model.project?.scenes ?? []).flatMap { $0.text.split { !$0.isLetter && $0 != "-" } }
        // Names are capitalized in the middle of a text; a first word may be one too.
        let names = Set(words.filter { $0.count > 2 && $0.first?.isUppercase == true }.map(String.init))
        return (selection?.labels ?? []) + names.sorted().prefix(60)
    }

    // MARK: A request

    private func carryOut(_ phrase: String) async throws {
        heard = phrase
        // "Сделай красным" with a part selected needs no agent.
        await finding?.value
        let quick = EditCommand.quick(phrase) ?? (currentSelection?.mask != nil ? EditCommand.quickPaint(phrase) : nil)
        if let command = quick, let context = makeContext() {
            (changes, problems) = await perform([command], context: context, title: phrase)
            return
        }
        if preferences.agent == .gemma, !StoryWriter.isDownloaded {
            waitingForDownload = phrase
            return
        }
        phase = .working("Thinking…")
        // The object under the last click may still be looked for.
        await finding?.value
        guard let context = makeContext() else { throw EditError.nothingOnScreen }
        let plan = try await makeAgent().plan(for: phrase, context: context)
        try Task.checkCancellation()

        let outcome = await perform(plan.commands, context: context, title: phrase)
        reply = plan.say
        changes = outcome.done.isEmpty && plan.say.isEmpty ? ["Nothing was changed"] : outcome.done
        problems = outcome.problems + plan.skipped.map { "The agent asked for something the app can't do: \($0)" }
        history += ["User: \(phrase)", "You: \(plan.say) (done: \(outcome.done.isEmpty ? "nothing" : outcome.done.joined(separator: "; ")))"]
        history = history.suffix(6)
    }

    func downloadModel() {
        guard let phrase = waitingForDownload else { return }
        start { voice in
            voice.heard = phrase
            voice.phase = .working("Loading \(StoryWriter.modelName)…")
            try await voice.model.storyWriter.load { [weak voice] in voice?.report($0) }
            try await voice.carryOut(phrase)
        }
    }

    private nonisolated func report(_ status: String) {
        Task { @MainActor in
            if case .working = phase { phase = .working(status) }
        }
    }

    private func makeAgent() async throws -> any EditAgent {
        switch preferences.agent {
        case .gemma:
            if let scene = model.localAnimationScene { throw VoiceError.memoryIsTaken(scene + 1) }
            return GemmaAgent(writer: model.storyWriter) { [weak self] in self?.report($0) }
        case .chatGPT:
            let account = chatGPT
            return OpenAIAgent(model: try await account.model(preferred: preferences.chatGPTModel)) { renew in
                try await account.token(renew: renew)
            }
        case .openAI:
            let key = try openAIKey()
            return OpenAIAgent(model: preferences.openAIModel) { _ in key }
        case .gemini:
            return GeminiAgent(model: preferences.geminiModel, apiKey: try geminiKey())
        }
    }

    private func openAIKey() throws -> String {
        preferences.loadKey()
        let key = preferences.openAIAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AgentError.needsKey("OpenAI") }
        return key
    }

    private func geminiKey() throws -> String {
        model.animation.loadKeys()
        let key = model.animation.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw AgentError.needsKey("Gemini") }
        return key
    }

    // MARK: Making the edits

    private func makeContext() -> EditContext? {
        guard model.isReady, let project = model.project, let timeline = model.timeline, !timeline.scenes.isEmpty else { return nil }
        names.update(for: project)
        return EditContext(project: project, timeline: timeline, time: model.previewTime, format: model.previewFormat,
                           language: model.sourceLanguage, shownLanguage: model.previewLanguage,
                           selection: currentSelection, names: names, history: history)
    }

    /// Makes the edits one by one. One that fails doesn't stop the others.
    private func perform(_ commands: [EditCommand], context: EditContext,
                         title: String) async -> (done: [String], problems: [String]) {
        var edit = Edit(title: title)
        var done: [String] = [], problems: [String] = []
        for command in commands {
            do {
                try Task.checkCancellation()
                done.append(try await perform(command, context: context, edit: &edit))
            } catch is CancellationError {
                break
            } catch {
                problems.append(error.localizedDescription)
            }
        }
        if !edit.steps.isEmpty {
            edits.append(edit)
            undone = []
        }
        return (done, problems)
    }

    /// Returns a few words about what was done, for the agent.
    private func perform(_ command: EditCommand, context: EditContext, edit: inout Edit) async throws -> String {
        guard let project = model.project else { throw EditError.nothingOnScreen }
        var editor = StoryEditor(project: project, settings: model.settings, pictures: model.prepared.map {
            .init(size: $0.pixelSize, focus: $0.focus)
        }, context: context)

        switch command {
        case .undo:
            guard let title = undo() else { return "Nothing to undo" }
            return "Undone: \(title)"
        case .play:
            model.play()
            return "Playing"
        case .stop:
            model.stop()
            return "Stopped"
        case .show(let number):
            let index = try editor.sceneIndex(number)
            model.select(index)
            return "Scene \(index + 1)"

        case .live(let number, let isOn):
            let index = try editor.sceneIndex(number)
            change(&edit) { model.setLive(isOn, forScene: index) }
            return "Scene \(index + 1): living picture \(isOn ? "on" : "off")"

        case .addSound(let scope, let query, let volume):
            return try await addSound(scope, query: query, volume: volume, editor: editor, edit: &edit)

        case .translate(let name):
            return try await translate(into: name, edit: &edit)

        case .recolor(let colour):
            return try await recolor(to: colour, context: context, edit: &edit)

        case .draw(let number, let prompt, let keep):
            return try await draw(scene: try editor.sceneIndex(number), prompt: prompt, keep: keep, title: edit.title)

        case .drawStory(let prompts, let onlyMissing):
            return try await drawStory(prompts: prompts, onlyMissing: onlyMissing, editor: editor, title: edit.title)

        default:
            guard let result = try editor.apply(command) else { return "" }
            change(&edit) {
                guard var state = model.editState else { return }
                state.project = editor.project
                state.transition = editor.settings.transition
                model.editState = state
            }
            if let id = result.selectedEmoji { model.selectedStickerID = id }
            show(result.show)
            return result.summary
        }
    }

    /// Remembers what `work` changes in the story, to take it back later.
    private func change(_ edit: inout Edit, _ work: () -> Void) {
        guard let before = model.editState else { return }
        work()
        guard let after = model.editState else { return }
        let step = StoryEditStep(title: edit.title, before: before, after: after)
        if !step.isEmpty { edit.steps.append(step) }
    }

    /// Moves the preview to where the change can be seen.
    private func show(_ place: StoryEditor.Show?) {
        switch place {
        case .scene(let index): if model.currentSceneIndex != index { model.select(index) }
        case .sceneStart(let index): model.select(index)
        case .sceneEnd(let index):
            model.select(index)
            model.showScene(index, atEnd: true)
        case nil: break
        }
    }

    private func addSound(_ scope: EditScope, query: String, volume: Double?, editor: StoryEditor,
                          edit: inout Edit) async throws -> String {
        guard let folder = model.project?.folderURL else { throw EditError.nothingOnScreen }
        let kind: SoundKind
        let sceneID: UUID?
        switch scope {
        case .story: (kind, sceneID) = (.music, nil)
        case .scene(let number): (kind, sceneID) = (.effect, editor.project.scenes[try editor.sceneIndex(number)].id)
        }
        report("Looking for “\(query)”…")
        let found = await model.searchSounds(query, kind: kind)
        guard let first = found.results.first else {
            throw found.notes.isEmpty ? EditError.nothingFound(query) : VoiceError.noSound(query, found.notes.joined(separator: " "))
        }
        var sound = try await SoundDownloader.download(first, into: folder, kind: kind)
        if let volume { sound.volume = min(max(volume, 0), 1) }
        change(&edit) {
            guard var state = model.editState, state.project.folderURL == folder else { return }
            if let sceneID {
                guard let index = state.project.scenes.firstIndex(where: { $0.id == sceneID }) else { return }
                state.project.scenes[index].sounds.append(sound)
            } else {
                state.project.music = sound
            }
            model.editState = state
        }
        return "\(kind == .music ? "Music" : "Sound") “\(first.credit.title)” added"
    }

    private func translate(into name: String, edit: inout Edit) async throws -> String {
        guard let language = StoryLanguage(spoken: name) else { throw VoiceError.unknownLanguage(name) }
        guard let project = model.project else { throw EditError.nothingOnScreen }
        let code = language.code
        guard code != model.sourceLanguage else {
            change(&edit) { model.previewLanguage = nil }
            return "The story's own language is shown"
        }
        let translated = try await StoryLocalizer.translate(project, to: code) { [weak self] done, total in
            self?.report("Translating: \(done) of \(total)")
        }
        change(&edit) {
            guard var state = model.editState, state.project.folderURL == project.folderURL else { return }
            for scene in translated.scenes {
                guard let text = scene.translations[code],
                      let index = state.project.scenes.firstIndex(where: { $0.id == scene.id }),
                      state.project.scenes[index].translations[code] == nil else { continue }
                state.project.scenes[index].translations[code] = text
            }
            if !state.project.languages.contains(code) { state.project.languages.append(code) }
            state.shownLanguage = code
            model.editState = state
        }
        return "\(language.name) is shown"
    }

    /// Repaints the selected part on this Mac and shows the result as a new variant of the scene's picture.
    private func recolor(to colour: PaintColor, context: EditContext, edit: inout Edit) async throws -> String {
        guard let selection = context.currentSelection, let mask = selection.mask else { throw EditError.noPart }
        guard let project = model.project,
              let index = project.scenes.firstIndex(where: { $0.id == selection.sceneID }) else { throw EditError.sceneGone }
        let source = project.scenes[index].imageURL
        let name = colour.name.lowercased().filter { $0.isLetter || $0.isNumber }
        let destination = project.folderURL.appendingPathComponent("Generated", isDirectory: true)
            .appendingPathComponent(String(format: "scene-%02d-%@-%d.png", index + 1, name, Int(Date().timeIntervalSince1970)))
        report("Repainting…")
        try await Task.detached(priority: .userInitiated) {
            try Recolorer.recolor(fileAt: source, part: mask, to: colour, writingTo: destination)
        }.value
        try Task.checkCancellation()
        change(&edit) {
            guard var state = model.editState, state.project.folderURL == project.folderURL,
                  let current = state.project.scenes.firstIndex(where: { $0.id == selection.sceneID }) else { return }
            var scene = state.project.scenes[current]
            // The picture before stays as the first variant, to go back to by hand.
            if scene.variants.isEmpty, !scene.isPlaceholder { scene.variants.append(scene.imageURL) }
            scene.variants.append(destination)
            scene.imageURL = destination
            scene.isPlaceholder = false
            state.project.scenes[current] = scene
            model.editState = state
        }
        show(.scene(index))
        let what = selection.labels.first.map { "\($0) " } ?? ""
        return "Scene \(index + 1): \(what)repainted \(colour.name)"
    }

    // MARK: Drawing in Apple's window

    /// Opens Apple's window filled in with the agent's description; the picture comes once the user confirms it.
    private func draw(scene index: Int, prompt: String, keep: Bool, title: String) async throws -> String {
        guard ImagePlaygroundViewController.isAvailable else { throw VoiceError.noImagePlayground }
        report("Opening Image Playground…")
        guard let brief = await model.appleBrief(forScene: index, prompt: prompt, keep: keep, undoTitle: title)
        else { throw EditError.sceneGone }
        model.drawWithApple([brief])
        show(.scene(index))
        return "Scene \(index + 1): Apple's window opens with “\(prompt)”\(keep ? " on the scene's picture" : ""); "
            + "the picture comes once the user picks it there"
    }

    /// Scene after scene in Apple's window, all with the story's hero and style; undone together.
    private func drawStory(prompts: [Int: String], onlyMissing: Bool, editor: StoryEditor,
                           title: String) async throws -> String {
        guard ImagePlaygroundViewController.isAvailable else { throw VoiceError.noImagePlayground }
        guard let count = model.project?.scenes.count, count > 0 else { throw EditError.nothingOnScreen }
        let batch = UUID()
        var briefs: [PictureBrief] = []
        // Scene numbers are the ones the agent saw.
        for number in 1...count {
            guard let index = try? editor.sceneIndex(number), let scene = model.project?.scenes[safe: index] else { continue }
            if onlyMissing, !scene.isPlaceholder { continue }
            let prompt = prompts[number]
            guard prompt != nil || !scene.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || !scene.picturePrompt.isEmpty else { continue }
            report("Preparing scene \(index + 1)…")
            // A new picture each time: the old ones would pull every scene towards the same frame.
            if let brief = await model.appleBrief(forScene: index, prompt: prompt, keep: false, batch: batch,
                                                  undoTitle: title) {
                briefs.append(brief)
            }
        }
        guard !briefs.isEmpty else { throw VoiceError.nothingToDraw }
        model.drawWithApple(briefs)
        return "Apple's window opens for \(briefs.count) scene(s), one after another; each picture comes once the user picks it"
    }

    /// A picture from Apple's window, which arrives after its request is over: it can be undone like
    /// the request, and every picture of one "draw the whole story" is undone together.
    func recordPicture(title: String, batch: UUID?, before: StoryEditStep.State, after: StoryEditStep.State) {
        let step = StoryEditStep(title: title, before: before, after: after)
        guard !step.isEmpty else { return }
        if let batch, edits.last?.batch == batch {
            edits[edits.count - 1].steps.append(step)
        } else {
            edits.append(Edit(title: title, steps: [step], batch: batch))
        }
        undone = []
    }

    // MARK: Undo

    var undoTitle: String? { edits.last?.title }
    var redoTitle: String? { undone.last?.title }

    /// Takes back the last request; edits made by hand since then stay. Returns what was undone.
    @discardableResult
    func undo() -> String? {
        guard let edit = edits.popLast(), var state = model.editState else { return nil }
        for step in edit.steps.reversed() { step.undo(&state) }
        model.editState = state
        undone.append(edit)
        return edit.title
    }

    func redo() {
        guard let edit = undone.popLast(), var state = model.editState else { return }
        for step in edit.steps { step.redo(&state) }
        model.editState = state
        edits.append(edit)
    }

    // MARK: Pointing

    /// What "this" is: the place pointed at, or the emoji selected by hand.
    private var currentSelection: EditSelection? {
        guard let index = model.currentSceneIndex, let scene = model.project?.scenes[safe: index] else { return nil }
        if let selection, selection.sceneID == scene.id { return selection }
        guard let id = model.selectedStickerID, let sticker = scene.stickers.first(where: { $0.id == id }) else { return nil }
        return EditSelection(sceneID: scene.id, emojiID: id, frame: box(of: sticker, scene: index))
    }

    /// The selection on the preview: 0…1 of the frame from the bottom-left. Nil when it isn't on screen.
    var highlight: CGRect? {
        guard let index = model.currentSceneIndex, let scene = model.project?.scenes[safe: index],
              let selection, selection.sceneID == scene.id else { return nil }
        if let id = selection.emojiID {
            return scene.stickers.first { $0.id == id }.map { box(of: $0, scene: index) }
        }
        guard let area = selection.area, let part = visiblePart(ofScene: index) else { return selection.frame }
        return CGRect(x: (area.minX - part.minX) / part.width, y: (area.minY - part.minY) / part.height,
                      width: area.width / part.width, height: area.height / part.height)
    }

    /// The outline of the selected part, and where the whole picture lies on the preview (0…1 of the frame
    /// from the bottom-left, larger than the frame when the camera is close).
    var highlightOutline: (image: CGImage, picture: CGRect)? {
        guard let selectionOverlay, let index = model.currentSceneIndex,
              let scene = model.project?.scenes[safe: index], selection?.sceneID == scene.id,
              let part = visiblePart(ofScene: index) else { return nil }
        return (selectionOverlay, CGRect(x: -part.minX / part.width, y: -part.minY / part.height,
                                         width: 1 / part.width, height: 1 / part.height))
    }

    /// "fox", "🦊", or "This place" when Vision has no word for it.
    var selectionTitle: String? {
        guard let selection, highlight != nil else { return nil }
        if let id = selection.emojiID { return model.findSticker(id)?.sticker.emoji }
        return selection.labels.first ?? "This place"
    }

    func clearSelection() {
        finding?.cancel()
        isFinding = false
        selection = nil
        selectionOverlay = nil
        model.selectedStickerID = nil
    }

    /// A click on the preview at `point`, 0…1 of the frame from the bottom-left: an emoji there, or the object in the picture.
    func point(at point: CGPoint) {
        guard let index = model.currentSceneIndex, let scene = model.project?.scenes[safe: index] else { return }
        model.stop()
        // The last emoji is drawn on top.
        if let sticker = scene.stickers.last(where: { box(of: $0, scene: index).contains(point) }) {
            clearSelection()
            model.selectedStickerID = sticker.id
            selection = EditSelection(sceneID: scene.id, emojiID: sticker.id, frame: CGRect(origin: point, size: .zero))
            return
        }
        // Shift-click adds a part: a cloak cut in two by a strap.
        let adds = NSEvent.modifierFlags.contains(.shift)
        find(EditSelection(sceneID: scene.id, frame: CGRect(origin: point, size: .zero)), scene: index, adding: adds)
    }

    /// A frame drawn on the preview around something.
    func circle(_ frame: CGRect) {
        guard let index = model.currentSceneIndex, let scene = model.project?.scenes[safe: index] else { return }
        model.stop()
        find(EditSelection(sceneID: scene.id, frame: frame), scene: index)
    }

    /// Finds what is at the selected place in the scene's picture, with Vision.
    private func find(_ wanted: EditSelection, scene index: Int, adding: Bool = false) {
        finding?.cancel()
        model.selectedStickerID = nil
        let previous = selection?.sceneID == wanted.sceneID ? selection?.mask : nil
        let previousLabels = selection?.labels ?? []
        selection = wanted
        if !adding { selectionOverlay = nil }
        guard let part = visiblePart(ofScene: index), let image = model.prepared[safe: index]?.image else { return }
        let frame = wanted.frame
        let place = CGRect(x: part.minX + frame.minX * part.width, y: part.minY + frame.minY * part.height,
                           width: frame.width * part.width, height: frame.height * part.height)
        isFinding = true
        finding = Task {
            var found = place.isEmpty
                ? await finder.part(at: place.origin, in: image, selected: adding ? nil : previous)
                : await finder.object(in: place, of: image)
            if adding, let previous, let mask = found.mask {
                let both = previous.union(mask)
                found = FoundObject(area: both.bounds ?? found.area,
                                    labels: previousLabels.isEmpty ? found.labels : previousLabels, mask: both)
            }
            let mask = found.mask
            let overlay = await Task.detached { mask?.overlay() }.value
            guard !Task.isCancelled else { return }
            isFinding = false
            selection?.area = found.area
            selection?.labels = found.labels
            selection?.mask = found.mask
            selectionOverlay = overlay
        }
    }

    /// The part of the scene's picture that is on screen at the playhead.
    private func visiblePart(ofScene index: Int) -> CGRect? {
        guard let prepared = model.prepared[safe: index], let timing = model.timeline?.scenes[safe: index] else { return nil }
        return CameraPlanner.normalizedPath(imageSize: prepared.pixelSize, aspect: model.previewFormat.aspect,
                                            focus: prepared.focus, move: timing.camera,
                                            framing: model.project?.scenes[safe: index]?.framing[model.previewFormat])
            .rect(at: model.stickerProgress(scene: index))
    }

    private func box(of sticker: SceneSticker, scene index: Int) -> CGRect {
        let value = sticker.value(at: model.stickerProgress(scene: index))
        let size = model.previewFormat.size
        let side = CGFloat(value.size) * min(size.width, size.height)
        let width = side / size.width, height = side / size.height
        return CGRect(x: value.position.x - width / 2, y: value.position.y - height / 2, width: width, height: height)
    }

    // MARK: Live conversation

    /// A minute of silence ends a conversation: a forgotten one must not cost money.
    private static let liveSilence: TimeInterval = 60

    func startLive() {
        guard preferences.isLiveOffered else { return }
        isPresented = true
        model.stop()
        start { voice in
            let provider = voice.preferences.liveProvider
            let key = provider == .openAI ? try voice.openAIKey() : try voice.geminiKey()
            guard let context = voice.makeContext() else { throw EditError.nothingOnScreen }
            voice.phase = .live(.connecting)
            voice.isLiveTurnOver = true
            let session = LiveSession(conversation: LiveConversation(provider: provider, model: voice.preferences.liveModel))
            voice.live = session
            session.onEvent = { [weak voice] in voice?.receive($0) }
            session.onLevel = { [weak voice] level in
                if voice?.isLive == true { voice?.level = level }
            }
            session.onCall = { [weak voice] in await voice?.answer($0) ?? .null }
            voice.lastLiveActivity = Date()
            let watch = Task { [weak voice] in await voice?.watchLive(session) }
            defer { watch.cancel() }
            try await session.run(apiKey: key, story: context.summary)
        }
    }

    private func watchLive(_ session: LiveSession) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, live === session, phase != .live(.connecting) else { continue }
            if session.isSpeaking { lastLiveActivity = Date() }
            let status: LiveStatus = session.isSpeaking ? .speaking : .listening
            if phase != .live(status) { phase = .live(status) }
            if Date().timeIntervalSince(lastLiveActivity) > Self.liveSilence {
                cancel()
                reply = "The live conversation ended after a minute of silence, so it doesn't cost money."
            }
        }
    }

    private func receive(_ event: LiveEvent) {
        lastLiveActivity = Date()
        switch event {
        case .ready:
            liveSince = Date()
            phase = .live(.listening)
        case .heard(let text, let isWhole):
            startLiveTurn()
            heard = isWhole ? text : heard + text
        case .said(let text):
            startLiveTurn()
            reply += text
        case .turnEnded:
            isLiveTurnOver = true
        case .ending:
            problems = ["The provider will end this conversation soon. Start a new one to go on."]
        case .problem(let message):
            problems = [message]
        case .voice, .interrupted, .calls:
            break
        }
    }

    /// The first words after an answer begin the next exchange. The user's words can come after the agent's first ones.
    private func startLiveTurn() {
        guard isLiveTurnOver else { return }
        isLiveTurnOver = false
        clearWords()
    }

    /// The live agent looks at the story or edits it.
    private func answer(_ call: LiveCall) async -> JSONValue {
        lastLiveActivity = Date()
        await finding?.value
        guard let context = makeContext() else { return ["error": "no story is open"] }
        switch call.name {
        case LiveConversation.lookTool:
            return ["story": .string(context.summary)]
        case LiveConversation.editTool:
            let plan = EditPlan(call.arguments)
            let title = heard.isEmpty ? "Voice edit" : heard
            let outcome = await perform(plan.commands, context: context, title: title)
            changes += outcome.done
            problems += outcome.problems
            return ["done": .array(outcome.done.map(JSONValue.string)),
                    "problems": .array((outcome.problems + plan.skipped.map { "not understood: \($0)" }).map(JSONValue.string))]
        default:
            return ["error": "there is no such tool"]
        }
    }
}

enum VoiceError: LocalizedError {
    case memoryIsTaken(Int)
    case unknownLanguage(String)
    case noSound(String, String)
    case noImagePlayground
    case nothingToDraw

    var errorDescription: String? {
        switch self {
        case .noImagePlayground:
            "Image Playground isn't available on this Mac. Turn on Apple Intelligence in System Settings."
        case .nothingToDraw: "There is no scene to draw: write the scenes' text first."
        case .memoryIsTaken(let scene):
            "Scene \(scene) is being animated on this Mac, and Gemma doesn't fit next to it. Wait for it, or pick another agent in Settings → Voice."
        case .unknownLanguage(let name): "“\(name)” isn't a language the app can translate into."
        case .noSound(let query, let notes): "No free sound was found for “\(query)”. \(notes)"
        }
    }
}

/// Gemma on this Mac as the editing agent: free, and nothing leaves the Mac.
struct GemmaAgent: EditAgent {
    let writer: StoryWriter
    let status: @Sendable (String) -> Void

    func answer(_ request: String, instructions: String) async throws -> String {
        try await writer.answer(request, instructions: instructions, status: status)
    }
}
