import AppKit
import CoreImage
import Observation
import StoryEngine
import SwiftUI

@MainActor
@Observable
final class StudioModel {
    private(set) var project: StoryProject?
    private(set) var prepared: [PreparedScene] = []
    private(set) var isLoading = false
    private(set) var exportProgress: Double?
    private(set) var results: [ExportResult] = []
    private(set) var previewImage: CGImage?
    private(set) var isPlaying = false
    /// Progress line per scene while its animation is being generated.
    private(set) var generationStatus: [UUID: GenerationProgress] = [:] {
        didSet {
            updateDockBadge()
            if generationStatus.isEmpty {
                downloadMeter.reset()
            } else if !generationStatus.values.contains(where: { $0.phase == .downloading }) {
                downloadMeter.stop()
            }
        }
    }
    /// Pictures being drawn per scene.
    private(set) var pictureJobs: [UUID: PictureJob] = [:]
    private(set) var isDrawingAll = false
    /// Pictures waiting for Apple's Image Playground window, which opens for them one after another.
    private(set) var pictureQueue = PictureQueue()
    let mlxSetup = MLXSetup()
    let downloadMeter = DownloadMeter()
    let modelStore = ModelStore()
    let wanSetup = WanSetup()
    var isWanSetupPresented = false
    var isMLXSetupPresented = false

    var settings = RenderSettings() { didSet { invalidatePreview() } }
    var formats: Set<OutputFormat> = Set(OutputFormat.allCases)
    var previewFormat: OutputFormat = .landscape16x9 { didSet { refreshPreview() } }
    var previewTime: Double = 0 { didSet { refreshPreview() } }
    var selectedSceneID: UUID?
    var isImporterPresented = false
    let recents = RecentProjects()
    var errorMessage: String?
    /// A scene's own problem (drawing, animating), shown inside that scene instead of an alert.
    var sceneErrors: [UUID: String] = [:]
    let animation = AnimationPreferences()

    @ObservationIgnored private var composers: [OutputFormat: FrameComposer] = [:]
    @ObservationIgnored private let ciContext = CIContext()
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var generationTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pictureTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var drawAllTask: Task<Void, Never>?

    init() {
        ModelMemory.shared.start()
        // Quitting: write the last second of edits, stop Wan and other commands (they outlive the app otherwise).
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareToQuit() }
        }
    }

    func prepareToQuit() {
        flushPendingSave()
        generationTasks.values.forEach { $0.cancel() }
        ProcessRunner.terminateAll()
    }

    var isReady: Bool { project != nil && prepared.count == project?.scenes.count }
    var isExporting: Bool { exportProgress != nil }
    var canExport: Bool { isReady && !formats.isEmpty && !isExporting }

    var timeline: Timeline? {
        previewProject.map { Timeline(project: $0, settings: settings) }
    }

    // MARK: Story from text

    let storyWriter = StoryWriter()
    var isNewStoryPresented = false
    /// What the language model is doing while it turns a story into scenes.
    private(set) var writingStatus: String?
    @ObservationIgnored private var writingTask: Task<Void, Never>?

    /// Stories made from text go here: ~/Documents/Story Studio/<title>.
    static var storiesFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Story Studio", isDirectory: true)
    }

    /// Splits `story` into scenes on this Mac (MLX), writes a new story folder and opens it.
    func makeStory(from story: String) {
        let text = story.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, writingStatus == nil else { return }
        // Gemma (about 4 GB) next to Wan is what restarts a 16 GB Mac.
        if let busy = localAnimationScene, MemoryInfo.isSmallMac {
            errorMessage = "Scene \(busy + 1) is animating on this Mac. Split the story when it is done, so the Mac keeps enough memory."
            return
        }
        writingStatus = "Starting…"
        writingTask = Task {
            defer { writingStatus = nil }
            do {
                let script = try await storyWriter.split(text) { line in
                    Task { @MainActor [weak self] in
                        guard self?.writingStatus != nil else { return }
                        self?.writingStatus = line
                    }
                }
                let folder = try script.makeProject(in: Self.storiesFolder, story: text)
                isNewStoryPresented = false
                open(folder)
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "Couldn't split the story: \(error.localizedDescription)"
            }
        }
    }

    func cancelWriting() {
        writingTask?.cancel()
        writingStatus = nil
    }

    // MARK: Languages

    /// The language shown in the preview; nil is the story's own.
    var previewLanguage: String? { didSet { invalidatePreview() } }
    /// Languages being translated right now, with "3 of 12" progress.
    private(set) var translating: [String: String] = [:]

    /// The story as the preview shows it: in `previewLanguage` when it has translations.
    var previewProject: StoryProject? {
        project.map { StoryLocalizer.project($0, in: previewLanguage, settings: settings) }
    }

    var sourceLanguage: String { project.map(StoryLocalizer.sourceLanguage) ?? "en" }

    func setLanguage(_ code: String, included: Bool) {
        guard project != nil else { return }
        if included {
            guard !project!.languages.contains(code) else { return }
            project!.languages.append(code)
            translate(to: code)
        } else {
            project!.languages.removeAll { $0 == code }
            if previewLanguage == code { previewLanguage = nil }
        }
        saveManifest()
    }

    func setTranslation(_ text: String, language: String, forScene index: Int) {
        // An emptied line is filled again by Translate Missing.
        update(index) { $0.translations[language] = text.isEmpty ? nil : text }
    }

    /// Fills in the missing translations with Apple Translate on this Mac.
    func translate(to code: String) {
        guard let project, translating[code] == nil else { return }
        translating[code] = "Translating…"
        Task {
            defer { translating[code] = nil }
            do {
                let translated = try await StoryLocalizer.translate(project, to: code) { done, total in
                    Task { @MainActor [weak self] in self?.translating[code] = "\(done) of \(total)" }
                }
                // Keep edits made meanwhile; only fill what is still missing.
                for (index, scene) in translated.scenes.enumerated() where index < (self.project?.scenes.count ?? 0) {
                    if let text = scene.translations[code], self.project?.scenes[index].translations[code] == nil {
                        self.project?.scenes[index].translations[code] = text
                    }
                }
                invalidatePreview()
                saveManifest()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Voice

    @ObservationIgnored private(set) lazy var voice = VoiceControl(model: self)

    /// Everything a voice edit can change, as one value: it can be compared with an earlier one and put back.
    var editState: StoryEditStep.State? {
        get {
            project.map { .init(project: $0, transition: settings.transition, shownLanguage: previewLanguage) }
        }
        set {
            guard let state = newValue, state.project.folderURL == project?.folderURL else { return }
            // A voice edit or its undo can switch a scene to another picture (a repainted one, or back).
            let changedPictures = state.project.scenes.filter { scene in
                project?.scenes.first { $0.id == scene.id }.map { $0.imageURL != scene.imageURL } ?? false
            }
            project = state.project
            for scene in changedPictures { reloadPicture(of: scene) }
            if settings.transition != state.transition { settings.transition = state.transition }
            if previewLanguage != state.shownLanguage { previewLanguage = state.shownLanguage }
            invalidatePreview()
            scheduleSave()
        }
    }

    var selectedIndex: Int? {
        guard let selectedSceneID else { return nil }
        return project?.scenes.firstIndex { $0.id == selectedSceneID }
    }

    // MARK: Loading

    func open(_ folder: URL) {
        // Edits of the story being left, typed in the last second, aren't lost.
        flushPendingSave()
        exportTask?.cancel()
        generationTasks.values.forEach { $0.cancel() }
        pictureTasks.values.forEach { $0.cancel() }
        drawAllTask?.cancel()
        stop()
        isLoading = true
        errorMessage = nil
        results = []
        prepared = []
        previewImage = nil
        composers = [:]
        selectedSceneID = nil
        voice.storyChanged()

        Task {
            defer { isLoading = false }
            do {
                let project = try StoryLoader.load(folder: folder)
                self.project = project
                recents.add(folder)
                prepared = try await StoryRenderer.prepare(project)
                selectedSceneID = project.scenes.first?.id
                previewTime = 0
                refreshPreview()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func saveManifest() {
        guard let project else { return }
        do {
            try StoryLoader.saveManifest(project)
            hasUnsavedEdits = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Scene edits

    private func update(_ index: Int, _ change: (inout StoryScene) -> Void) {
        guard let count = project?.scenes.count, index < count else { return }
        change(&project!.scenes[index])
        invalidatePreview()
        scheduleSave()
    }

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var hasUnsavedEdits = false

    /// Writes edits still waiting for `scheduleSave`'s pause right now.
    private func flushPendingSave() {
        saveTask?.cancel()
        saveTask = nil
        if hasUnsavedEdits { saveManifest() }
    }

    /// Edits (text, prompt, framing, length) are written to scenes.json shortly after typing stops,
    /// so nothing is lost when the app quits.
    private func scheduleSave() {
        hasUnsavedEdits = true
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            saveManifest()
        }
    }

    func setText(_ text: String, forScene index: Int) { update(index) { $0.text = text } }
    func setPrompt(_ prompt: String, forScene index: Int) { update(index) { $0.prompt = prompt } }
    func setPicturePrompt(_ prompt: String, forScene index: Int) { update(index) { $0.picturePrompt = prompt } }
    func setUseClip(_ use: Bool, forScene index: Int) { update(index) { $0.useClip = use } }

    /// Scenes whose subject is being cut out right now.
    private(set) var findingSubject: Set<UUID> = []

    /// "Living picture": cut the subject out once (Vision), then the renderer moves it.
    func setLive(_ live: Bool, forScene index: Int) {
        guard let scene = project?.scenes[safe: index] else { return }
        update(index) { $0.isLive = live }
        guard live, index < prepared.count, prepared[index].subject == nil else { return }
        let id = scene.id
        var updated = scene
        updated.isLive = true
        findingSubject.insert(id)
        Task {
            defer { findingSubject.remove(id) }
            guard let ready = try? await StoryRenderer.prepareScene(updated),
                  let current = self.index(of: id), current < prepared.count else { return }
            // No separate subject (a slide, a landscape): the whole picture moves gently instead.
            prepared[current].subject = ready.subject
            invalidatePreview()
            // Only while that scene is still on screen: the cut-out can take seconds, and the user may have moved on.
            if currentSceneIndex == current { showScene(current) }
        }
    }

    /// `nil` returns the scene to automatic length (text or clip).
    func setDuration(_ duration: Double?, forScene index: Int) {
        update(index) { $0.duration = duration.map { max($0, 1) } }
    }

    /// The animation ends on the next scene's picture, so the clip flows into the following scene.
    func setEndsOnNextPicture(_ on: Bool, forScene index: Int) {
        guard let scenes = project?.scenes else { return }
        let next = index + 1 < scenes.count ? scenes[index + 1].imageURL : nil
        update(index) { $0.endImageURL = on ? next : nil }
    }

    func framing(forScene index: Int, format: OutputFormat) -> CameraFraming? {
        guard let project, index < prepared.count, let timeline else { return nil }
        if let manual = project.scenes[index].framing[format] { return manual }
        return CameraPlanner.automaticFraming(imageSize: prepared[index].pixelSize, format: format,
                                              focus: prepared[index].focus, move: timeline.scenes[index].camera)
    }

    func setFraming(_ framing: CameraFraming?, forScene index: Int, format: OutputFormat) {
        update(index) { $0.framing[format] = framing }
    }

    func isFramingManual(forScene index: Int, format: OutputFormat) -> Bool {
        project?.scenes[index].framing[format] != nil
    }

    func select(_ index: Int) {
        guard let scene = project?.scenes[index] else { return }
        selectedSceneID = scene.id
        showScene(index)
    }

    func showScene(_ index: Int, atEnd: Bool = false) {
        guard let timeline, index < timeline.scenes.count else { return }
        let scene = timeline.scenes[index]
        let next = index + 1 < timeline.scenes.count ? timeline.scenes[index + 1].transitionDuration : 0
        previewTime = atEnd ? scene.end - next - 0.05 : scene.start + scene.transitionDuration + 0.05
    }

    // MARK: Preview and playback

    private func invalidatePreview() {
        composers = [:]
        refreshPreview()
    }

    private func refreshPreview() {
        guard isReady, let project else { return }
        let composer: FrameComposer
        if let cached = composers[previewFormat] {
            composer = cached
        } else {
            let shown = StoryLocalizer.project(project, in: previewLanguage, settings: settings)
            composer = FrameComposer(project: shown, prepared: prepared, format: previewFormat, settings: settings)
            composers[previewFormat] = composer
        }
        // Render off the main thread; while one frame renders, newer requests collapse into one.
        guard !isRenderingPreview else {
            needsPreviewRender = true
            return
        }
        isRenderingPreview = true
        let time = min(previewTime, composer.timeline.duration)
        let scale: CGFloat = isPlaying ? 0.5 : 1
        let context = ciContext
        previewQueue.async { [weak self] in
            let image = composer.cgImage(at: time, context: context, scale: scale)
            DispatchQueue.main.async {
                guard let self else { return }
                self.previewImage = image
                self.isRenderingPreview = false
                if self.needsPreviewRender {
                    self.needsPreviewRender = false
                    self.refreshPreview()
                }
            }
        }
    }

    @ObservationIgnored private let previewQueue = DispatchQueue(label: "StoryStudio.preview", qos: .default)
    @ObservationIgnored private var isRenderingPreview = false
    @ObservationIgnored private var needsPreviewRender = false

    func togglePlayback() {
        isPlaying ? stop() : play()
    }

    func play() {
        guard isReady, let duration = timeline?.duration, duration > 0 else { return }
        if previewTime >= duration - 0.05 { previewTime = 0 }
        isPlaying = true
        let startTime = previewTime
        let clock = ContinuousClock()
        let started = clock.now
        playTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, self.isPlaying else { return }
                let elapsed = started.duration(to: clock.now)
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                if startTime + seconds >= duration {
                    self.previewTime = duration
                    self.stop()
                    return
                }
                self.previewTime = startTime + seconds
            }
        }
    }

    func stop() {
        guard isPlaying else { return }
        isPlaying = false
        playTask?.cancel()
        playTask = nil
        refreshPreview()
    }

    // MARK: Animation

    func isGenerating(_ index: Int) -> Bool {
        guard let id = project?.scenes[index].id else { return false }
        return generationStatus[id] != nil
    }

    struct DownloadConfirmation: Identifiable {
        let id = UUID()
        let sceneID: UUID
        let repo: String
        let size: ModelSizeProbe.Info
        let alreadyCached: Int64

        var memory: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }
        var freeDisk: Int64? {
            let values = try? FileManager.default.homeDirectoryForCurrentUser
                .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            return values?.volumeAvailableCapacityForImportantUsage
        }
        var fitsInMemory: Bool { size.bytes < memory * 8 / 10 }
        var fitsOnDisk: Bool { freeDisk.map { size.bytes - alreadyCached < $0 } ?? true }
    }

    /// Shown before the first animation downloads a model, with its real size.
    var pendingDownload: DownloadConfirmation?
    @ObservationIgnored private var checkedRepos: Set<String> = []

    var pendingMemoryWarning: MemoryWarning?
    @ObservationIgnored private let memoryGuard = MemoryPressureGuard()
    /// Scenes stopped by the memory guard, so their error says why.
    @ObservationIgnored private var stoppedForMemory: Set<UUID> = []
    /// Below this, a local video model will push the Mac into heavy swapping.
    static let memoryNeededForLocalAnimation: UInt64 = 8 * 1_073_741_824

    func animateAnyway(_ warning: MemoryWarning) {
        pendingMemoryWarning = nil
        guard let index = project?.scenes.firstIndex(where: { $0.id == warning.sceneID }) else { return }
        generateAnimation(forScene: index, sizeChecked: true, memoryChecked: true)
    }

    func generateAnimation(forScene index: Int, sizeChecked: Bool = false, memoryChecked: Bool = false) {
        guard let project, index < project.scenes.count, index < prepared.count else { return }
        if !sizeChecked, animation.kind == .mlxVideo, !animation.needsMLXSetup,
           !checkedRepos.contains(animation.effectiveModelRepo) {
            checkModelSize(thenAnimate: project.scenes[index].id)
            return
        }
        let scene = project.scenes[index]
        let typed = scene.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = typed.isEmpty ? Self.defaultAnimationPrompt : typed
        if animation.needsWanSetup {
            wanSetup.variant = animation.wanVariant
            wanSetup.pendingSceneID = scene.id
            isWanSetupPresented = true
            return
        }
        if animation.needsMLXSetup {
            // Offer to set it up instead of failing; the animation starts once setup finishes.
            mlxSetup.pendingSceneID = scene.id
            isMLXSetupPresented = true
            return
        }
        let isLocal = animation.kind == .wan || animation.kind == .mlxVideo
        if isLocal, let busy = localAnimationScene {
            sceneErrors[scene.id] = "Scene \(busy + 1) is still animating on this Mac. Wait for it to finish: two clips at once don't fit in memory. Veo and Grok can run alongside."
            return
        }
        if isLocal, !memoryChecked {
            // This app's own models (Gemma, Stable Audio) are freed first: counted as taken, they would
            // make the warning below appear when the Mac in fact has room for Wan.
            let id = scene.id
            generationStatus[id] = GenerationProgress()
            Task {
                await ModelMemory.shared.unloadAll()
                generationStatus[id] = nil
                guard let index = self.index(of: id) else { return }
                if let available = MemoryInfo.available, available < Self.memoryNeededForLocalAnimation {
                    pendingMemoryWarning = MemoryWarning(sceneID: id, available: available)
                } else {
                    generateAnimation(forScene: index, sizeChecked: true, memoryChecked: true)
                }
            }
            return
        }
        let animator: SceneAnimator
        do {
            animator = try animation.makeAnimator()
        } catch {
            sceneErrors[scene.id] = error.localizedDescription
            return
        }
        sceneErrors[scene.id] = nil

        let folder = project.folderURL.appendingPathComponent("Clips", isDirectory: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let output = folder.appendingPathComponent(String(format: "scene-%02d-%d.mp4", index + 1, stamp))
        let size = prepared[index].pixelSize
        let request = AnimationRequest(image: scene.imageURL,
                                       endImage: animator.supportsEndFrame ? scene.endImageURL : nil,
                                       prompt: prompt, duration: animation.clipDuration,
                                       aspect: size.width / size.height, output: output)
        let id = scene.id
        generationStatus[id] = GenerationProgress()
        Notifier.requestPermission()
        if isLocal {
            localGenerations.insert(id)
            startMemoryGuard()
        }
        generationTasks[id] = Task {
            defer {
                localGenerations.remove(id)
                generationStatus[id] = nil
                generationTasks[id] = nil
                if generationTasks.isEmpty { memoryGuard.stop() }
            }
            do {
                // The story model keeps about 4 GB and the sound model 3.5 GB; Wan needs them more.
                if isLocal { await ModelMemory.shared.unloadAll() }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try await animator.animate(request) { line in
                    Task { @MainActor [weak self] in
                        guard let self, self.generationStatus[id] != nil else { return }
                        self.generationStatus[id]?.consume(line)
                        if self.generationStatus[id]?.phase == .downloading { self.downloadMeter.start() }
                    }
                }
                let clip = try await PreparedClip.load(output)
                attach(clip, toScene: id)
                Notifier.post(title: "Scene \(index + 1) is animated",
                              body: String(format: "%.1f s clip is ready under the picture.", clip.duration))
            } catch where stoppedForMemory.remove(id) != nil {
                sceneErrors[id] = Self.stoppedForMemoryMessage(scene: index + 1)
            } catch is CancellationError {
                return
            } catch {
                sceneErrors[id] = error.localizedDescription
                Notifier.post(title: "Scene \(index + 1) couldn't be animated", body: error.localizedDescription)
            }
        }
    }

    /// Scenes being animated on this Mac (Wan, LTX), as opposed to the cloud.
    private var localGenerations: Set<UUID> = []

    /// Index of a scene animating on this Mac right now, if any.
    var localAnimationScene: Int? {
        project?.scenes.firstIndex { localGenerations.contains($0.id) }
    }

    /// On critical memory pressure every on-device job is stopped (the generator process is killed).
    private func startMemoryGuard() {
        memoryGuard.onCritical = { [weak self] in
            guard let self else { return }
            for (id, task) in self.generationTasks {
                self.stoppedForMemory.insert(id)
                task.cancel()
            }
        }
        memoryGuard.start()
    }

    static func stoppedForMemoryMessage(scene: Int) -> String {
        """
        Scene \(scene): stopped to protect the Mac. It ran out of memory, and going on could freeze or restart it.

        Close browser tabs and other apps, then try again with a smaller size, fewer steps or a shorter clip \
        (Settings → Animation). Or use Living picture, Veo or Grok: they need no memory on this Mac.
        """
    }

    func cancelAnimation(forScene index: Int) {
        guard let id = project?.scenes[index].id else { return }
        generationTasks[id]?.cancel()
    }

    private func attach(_ clip: PreparedClip, toScene id: UUID) {
        guard let index = project?.scenes.firstIndex(where: { $0.id == id }), index < prepared.count else { return }
        prepared[index].clip = clip
        update(index) {
            $0.clip = SceneClip(url: clip.url, duration: clip.duration)
            $0.useClip = true
        }
        // Keep the result even if the app is closed before "Save".
        saveManifest()
    }

    /// Used when the prompt field is empty: gentle life that keeps the picture (and any text on it) intact.
    static let defaultAnimationPrompt = "Subtle natural motion, soft light flicker and slow gentle camera drift. Keep the composition, faces and all text unchanged and readable."

    /// Running animations as a badge on the Dock icon, so progress is visible from other apps.
    private func updateDockBadge() {
        let count = generationStatus.count
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    /// Looks up the model's size on Hugging Face; asks before a big first download.
    private func checkModelSize(thenAnimate sceneID: UUID) {
        let repo = animation.effectiveModelRepo
        generationStatus[sceneID] = GenerationProgress()
        Task {
            let size = try? await ModelSizeProbe.size(of: repo)
            let cached = await DownloadMeter.size(of: DownloadMeter.cacheFolder.appendingPathComponent(DownloadMeter.cacheName(of: repo)))
            generationStatus[sceneID] = nil
            guard let index = project?.scenes.firstIndex(where: { $0.id == sceneID }) else { return }
            if let size, cached < size.bytes * 99 / 100 {
                pendingDownload = DownloadConfirmation(sceneID: sceneID, repo: repo, size: size, alreadyCached: cached)
            } else {
                // Already downloaded, or Hugging Face can't be reached: go ahead.
                checkedRepos.insert(repo)
                if let size { downloadMeter.expected = size.bytes }
                generateAnimation(forScene: index, sizeChecked: true)
            }
        }
    }

    func confirmDownload(_ confirmation: DownloadConfirmation) {
        pendingDownload = nil
        checkedRepos.insert(confirmation.repo)
        downloadMeter.expected = confirmation.size.bytes
        downloadMeter.alreadyCached = confirmation.alreadyCached
        guard let index = project?.scenes.firstIndex(where: { $0.id == confirmation.sceneID }) else { return }
        generateAnimation(forScene: index, sizeChecked: true)
    }

    /// Called by the Wan sheet when the model is converted and ready.
    func wanSetupFinished() {
        if let command = MLXVideoInstaller().installedExecutable { animation.mlxExecutable = command.path }
        animation.kind = .wan
        animation.wanVariant = wanSetup.variant
        if let id = wanSetup.pendingSceneID, let index = project?.scenes.firstIndex(where: { $0.id == id }) {
            wanSetup.pendingSceneID = nil
            generateAnimation(forScene: index)
        }
    }

    /// Called by the setup sheet when mlx-video is ready.
    func mlxSetupFinished(_ command: URL) {
        animation.mlxExecutable = command.path
        if let id = mlxSetup.pendingSceneID, let index = project?.scenes.firstIndex(where: { $0.id == id }) {
            mlxSetup.pendingSceneID = nil
            generateAnimation(forScene: index)
        }
    }

    // MARK: Pictures

    struct PictureJob {
        var status: String
        var expected: Int
        var received = 0
    }

    var placeholderCount: Int { project?.scenes.filter(\.isPlaceholder).count ?? 0 }

    private func index(of id: UUID) -> Int? {
        project?.scenes.firstIndex { $0.id == id }
    }

    /// A new scene with only text: it gets a stand-in card until a picture is drawn for it.
    func addScene(after index: Int?) {
        guard let project, isReady else { return }
        let position = min((index ?? project.scenes.count - 1) + 1, project.scenes.count)
        let url = project.folderURL.appendingPathComponent("Generated", isDirectory: true)
            .appendingPathComponent("placeholder-\(UUID().uuidString.prefix(8)).png")
        do {
            try PlaceholderImage.write(number: position + 1, text: "", to: url)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        var scene = StoryScene(imageURL: url, text: "")
        scene.isPlaceholder = true
        Task {
            do {
                let ready = try await StoryRenderer.prepareScene(scene)
                withAnimation(.smooth) {
                    self.project?.scenes.insert(scene, at: position)
                    prepared.insert(ready, at: position)
                    selectedSceneID = scene.id
                }
                invalidatePreview()
                scheduleSave()
                showScene(position)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func removeScene(_ index: Int) {
        guard let project, project.scenes.count > 1, index < project.scenes.count, index < prepared.count else { return }
        let id = project.scenes[index].id
        pictureTasks[id]?.cancel()
        generationTasks[id]?.cancel()
        pictureQueue.remove(scene: id)
        withAnimation(.smooth) {
            self.project?.scenes.remove(at: index)
            prepared.remove(at: index)
        }
        invalidatePreview()
        scheduleSave()
    }

    func isDrawing(_ index: Int) -> Bool {
        guard let id = project?.scenes[safe: index]?.id else { return false }
        return pictureJobs[id] != nil || pictureQueue.contains(scene: id)
    }

    /// Pictures are drawn in Apple's Image Playground window rather than by a model on this Mac.
    var drawsWithApple: Bool { animation.pictureKind == .imagePlayground }

    func drawPictures(forScene index: Int) {
        guard let scene = project?.scenes[index], pictureJobs[scene.id] == nil else { return }
        let id = scene.id
        if drawsWithApple {
            Task {
                guard let index = self.index(of: id), let brief = await appleBrief(forScene: index) else { return }
                drawWithApple([brief])
            }
            return
        }
        pictureTasks[id] = Task { await drawPictures(sceneID: id) }
    }

    /// Draws every scene that still has a stand-in, one after another: the generator loads once
    /// and memory stays flat, and each picture appears in its row as soon as it is ready.
    func drawMissingPictures() {
        guard !isDrawingAll, let scenes = project?.scenes else { return }
        let ids = scenes.filter {
            $0.isPlaceholder && pictureJobs[$0.id] == nil && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }.map(\.id)
        guard !ids.isEmpty else { return }
        if drawsWithApple {
            Task {
                var briefs: [PictureBrief] = []
                for id in ids {
                    if let index = index(of: id), let brief = await appleBrief(forScene: index) { briefs.append(brief) }
                }
                drawWithApple(briefs)
            }
            return
        }
        isDrawingAll = true
        drawAllTask = Task {
            defer { isDrawingAll = false }
            for id in ids {
                if Task.isCancelled { return }
                await drawPictures(sceneID: id)
            }
        }
    }

    func cancelPictures(forScene index: Int) {
        guard let id = project?.scenes[index].id else { return }
        pictureTasks[id]?.cancel()
        if isDrawingAll { drawAllTask?.cancel() }
    }

    private func drawPictures(sceneID id: UUID) async {
        guard let project, let index = index(of: id) else { return }
        let scene = project.scenes[index]
        let description = scene.picturePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = description.isEmpty ? scene.text.trimmingCharacters(in: .whitespacesAndNewlines) : description
        guard !text.isEmpty else {
            sceneErrors[id] = "Write what to draw, or the scene text: the picture is drawn from it."
            return
        }
        sceneErrors[id] = nil

        let generator = animation.makeImageGenerator()
        let count = max(1, min(animation.variantCount, 4))
        var request = ImageRequest(
            text: text, title: project.title, styleHint: animation.styleHint,
            reference: scene.isPlaceholder ? nil : scene.imageURL, count: count,
            outputFolder: project.folderURL.appendingPathComponent("Generated", isDirectory: true),
            baseName: String(format: "scene-%02d-%d", index + 1, Int(Date().timeIntervalSince1970))
        )
        request.isDescription = !description.isEmpty

        withAnimation(.smooth) { pictureJobs[id] = PictureJob(status: "Starting…", expected: count) }
        defer {
            withAnimation(.smooth) { pictureJobs[id] = nil }
            pictureTasks[id] = nil
        }
        do {
            try await generator.generate(request, onImage: { url in
                Task { @MainActor [weak self] in self?.addVariant(url, toScene: id) }
            }, status: { line in
                Task { @MainActor [weak self] in self?.pictureJobs[id]?.status = line }
            })
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { sceneErrors[id] = error.localizedDescription }
        }
    }

    private func addVariant(_ url: URL, toScene id: UUID, select: Bool = false) {
        guard let index = index(of: id), let scene = project?.scenes[index] else { return }
        withAnimation(.smooth) {
            if scene.variants.isEmpty, !scene.isPlaceholder {
                // Keep the original picture as the first choice.
                project?.scenes[index].variants.append(scene.imageURL)
            }
            project?.scenes[index].variants.append(url)
            pictureJobs[id]?.received += 1
        }
        // A stand-in is replaced by the first picture that arrives; a real picture stays until the user picks.
        if select || project?.scenes[index].isPlaceholder == true {
            selectVariant(url, forScene: index)
        } else {
            saveManifest()
        }
    }

    // MARK: Drawing in Apple's window

    /// What Apple's window gets for a scene: an English description, the story's hero and style, the frame
    /// of the preview format and, unless it is a new picture, the scene's picture.
    /// `prompt`: the agent's English description; nil draws from the scene's own description or text.
    /// `keep`: true changes the picture that is there, false draws a new one, nil lets Apple decide.
    func appleBrief(forScene index: Int, prompt: String? = nil, keep: Bool? = nil, batch: UUID? = nil,
                    undoTitle: String? = nil) async -> PictureBrief? {
        guard let project, let scene = project.scenes[safe: index] else { return nil }
        let id = scene.id
        let picture = scene.isPlaceholder || keep == false ? nil : scene.imageURL
        var text = prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var source = picture
        if text.isEmpty {
            let description = scene.picturePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let input = await PlaygroundInput.prepare(
                text: description.isEmpty ? scene.text.trimmingCharacters(in: .whitespacesAndNewlines) : description,
                title: nil, reference: picture, addSlideText: description.isEmpty)
            if input.untranslated {
                // The window still opens, with the hero and style, to type the rest in.
                sceneErrors[id] = PlaygroundInput.translationHelp
            } else {
                text = input.text
            }
            source = input.reference
        } else if let picture {
            // A slide full of text is passed without its text, which the window would fail on.
            source = await PlaygroundInput.prepare(text: "", title: nil, reference: picture, addSlideText: false).reference
        }
        // Words typed by hand may be in any language; the window reads only some.
        let style = project.look.style.trimmingCharacters(in: .whitespaces).isEmpty ? animation.styleHint : project.look.style
        let look = StoryLook(hero: await PlaygroundInput.english(project.look.hero) ?? "",
                             style: await PlaygroundInput.english(style) ?? "")
        let title = await PlaygroundInput.english(project.title)
        guard let current = self.index(of: id) else { return nil }
        let strategy: PictureBrief.Strategy = switch keep {
        case true?: .edit
        case false?: .new
        case nil: .automatic
        }
        return PictureBrief(sceneID: id, sceneNumber: current + 1, prompt: text, look: look, title: title,
                            source: source, strategy: strategy, frame: previewFormat.size,
                            batch: batch, undoTitle: undoTitle)
    }

    func drawWithApple(_ briefs: [PictureBrief]) {
        guard !briefs.isEmpty else { return }
        for brief in briefs { sceneErrors[brief.sceneID] = nil }
        withAnimation(.smooth) { pictureQueue.add(briefs) }
    }

    /// Apple's window gave back a picture (a temporary file): it is kept with the story and becomes
    /// the scene's picture, as a new variant. Then the next window opens.
    func applePictureCreated(_ temporaryURL: URL) {
        guard let brief = pictureQueue.current else { return }
        defer { withAnimation(.smooth) { _ = pictureQueue.finish() } }
        guard let project, let index = index(of: brief.sceneID), var state = editState else { return }
        let folder = project.folderURL.appendingPathComponent("Generated", isDirectory: true)
        let url = folder.appendingPathComponent(String(format: "scene-%02d-apple-%d.%@", index + 1,
                                                       Int(Date().timeIntervalSince1970 * 1000),
                                                       temporaryURL.pathExtension.isEmpty ? "png" : temporaryURL.pathExtension))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: temporaryURL, to: url)
        } catch {
            sceneErrors[brief.sceneID] = error.localizedDescription
            return
        }
        let before = state
        var scene = state.project.scenes[index]
        // The picture before stays as the first variant, to go back to by hand.
        if scene.variants.isEmpty, !scene.isPlaceholder { scene.variants.append(scene.imageURL) }
        scene.variants.append(url)
        scene.imageURL = url
        scene.isPlaceholder = false
        state.project.scenes[index] = scene
        withAnimation(.smooth) { editState = state }
        if let title = brief.undoTitle {
            voice.recordPicture(title: title, batch: brief.batch, before: before, after: state)
        }
        if currentSceneIndex != index { select(index) }
    }

    /// The window was closed without a picture. With more scenes to draw, the rest waits for the person.
    func applePictureCancelled() {
        withAnimation(.smooth) { pictureQueue.cancelCurrent() }
    }

    func continueApplePictures() {
        withAnimation(.smooth) { pictureQueue.resume() }
    }

    func stopApplePictures() {
        withAnimation(.smooth) { pictureQueue.stop() }
    }

    /// The hero and style typed by hand; they go into every picture Apple draws for the story.
    func setLook(hero: String? = nil, style: String? = nil) {
        guard project != nil else { return }
        if let hero { project?.look.hero = hero }
        if let style { project?.look.style = style }
        scheduleSave()
    }

    /// Prepares a scene's picture again after it was switched to another file.
    private func reloadPicture(of scene: StoryScene) {
        let id = scene.id, url = scene.imageURL
        Task {
            do {
                let ready = try await StoryRenderer.prepareScene(scene)
                guard let current = self.index(of: id), current < prepared.count,
                      project?.scenes[current].imageURL == url else { return }
                withAnimation(.smooth) { prepared[current] = ready }
                invalidatePreview()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func selectVariant(_ url: URL, forScene index: Int) {
        guard var scene = project?.scenes[safe: index], scene.imageURL != url else { return }
        let id = scene.id
        scene.imageURL = url
        scene.isPlaceholder = false
        Task {
            do {
                let ready = try await StoryRenderer.prepareScene(scene)
                guard let current = self.index(of: id), current < prepared.count else { return }
                withAnimation(.smooth) {
                    project?.scenes[current].imageURL = url
                    project?.scenes[current].isPlaceholder = false
                    prepared[current] = ready
                }
                invalidatePreview()
                saveManifest()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: Sounds

    let soundPreferences = SoundPreferences()
    let soundSearch = SoundSearch()
    /// Search results being downloaded into the story, by result id.
    private(set) var soundDownloads: Set<String> = []

    func sounds(for target: SoundTarget) -> [SceneSound] {
        switch target {
        case .story: project?.music.map { [$0] } ?? []
        case .scene(let id): index(of: id).flatMap { project?.scenes[$0].sounds } ?? []
        }
    }

    /// A first query for the picker, from the scene's picture description or text.
    func suggestedSoundQuery(for target: SoundTarget) -> String {
        switch target {
        case .story:
            // The story's mood: the words that come up most across all scenes.
            let words = (project?.scenes ?? []).flatMap { GentleQuery.keywords(from: GentleQuery.sceneText($0), limit: 3) }
            let counts = Dictionary(words.map { ($0, 1) }, uniquingKeysWith: +)
            return counts.sorted { $0.value > $1.value }.prefix(2).map(\.key).joined(separator: " ")
        case .scene(let id):
            return index(of: id).flatMap { project?.scenes[$0] }.map(GentleQuery.suggestion) ?? ""
        }
    }

    func searchSounds(_ query: String, kind: SoundKind) async -> SoundSearchOutcome {
        let sources = soundPreferences.sources
        if sources.contains(.freesound) { soundPreferences.loadKey() }
        let key = soundPreferences.freesoundAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return await soundSearch.search(query, kind: kind, sources: sources, freesoundKey: key)
    }

    /// Downloads the sound into the story's Sounds folder and puts it under the scene (or the story).
    func addSound(_ result: SoundResult, kind: SoundKind, to target: SoundTarget) {
        guard let folder = project?.folderURL, !soundDownloads.contains(result.id) else { return }
        soundDownloads.insert(result.id)
        Task {
            defer { soundDownloads.remove(result.id) }
            do {
                let sound = try await SoundDownloader.download(result, into: folder, kind: kind)
                changeSounds(target) { sounds in
                    // The story has one music track; a scene can have several sounds.
                    if case .story = target { sounds = [sound] } else { sounds.append(sound) }
                }
            } catch {
                if case .scene(let id) = target {
                    sceneErrors[id] = "Couldn't download “\(result.credit.title)”: \(error.localizedDescription)"
                } else {
                    errorMessage = "Couldn't download “\(result.credit.title)”: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Makes sounds on this Mac (Stable Audio 3 through MLX).
    let soundGenerator = SoundGenerator()

    /// Makes a sound from a few words and puts it under the scene (or the story). Returns the error to show.
    func generateSound(_ prompt: String, duration: Double, kind: SoundKind, for target: SoundTarget) async -> String? {
        guard let folder = project?.folderURL else { return "Open a story first." }
        // Wan is far heavier: both on a 16 GB Mac is what restarts it.
        if !localGenerations.isEmpty, MemoryInfo.isSmallMac {
            return "A clip is being made on this Mac. Make the sound when it is done, so the Mac keeps enough memory."
        }
        do {
            let sound = try await soundGenerator.make(prompt: prompt, duration: duration, kind: kind, storyFolder: folder)
            changeSounds(target) { sounds in
                if case .story = target { sounds = [sound] } else { sounds.append(sound) }
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return "Couldn't make the sound: \(error.localizedDescription)"
        }
    }

    /// Paid music from Lyria with the Gemini key. Returns the error to show.
    func generateLyriaMusic(_ prompt: String, for target: SoundTarget) async -> String? {
        guard let folder = project?.folderURL else { return "Open a story first." }
        animation.loadKeys()
        let key = animation.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return LyriaError.noKey.localizedDescription }
        do {
            let sound = try await soundGenerator.makeWithLyria(prompt: prompt, model: soundPreferences.lyriaModel,
                                                               apiKey: key, storyFolder: folder)
            changeSounds(target) { sounds in
                if case .story = target { sounds = [sound] } else { sounds.append(sound) }
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            return "Couldn't make the music: \(error.localizedDescription)"
        }
    }

    func removeSound(_ id: UUID, from target: SoundTarget) {
        changeSounds(target) { $0.removeAll { $0.id == id } }
    }

    func setSoundVolume(_ volume: Double, id: UUID, target: SoundTarget) {
        changeSounds(target) { sounds in
            if let i = sounds.firstIndex(where: { $0.id == id }) { sounds[i].volume = min(max(volume, 0), 1) }
        }
    }

    func setSoundLoops(_ loops: Bool, id: UUID, target: SoundTarget) {
        changeSounds(target) { sounds in
            if let i = sounds.firstIndex(where: { $0.id == id }) { sounds[i].loops = loops }
        }
    }

    func setSoundDelay(_ delay: Double, id: UUID, target: SoundTarget) {
        changeSounds(target) { sounds in
            if let i = sounds.firstIndex(where: { $0.id == id }) { sounds[i].delay = max(delay, 0) }
        }
    }

    /// Sounds don't change the picture, so the preview isn't redrawn: a volume slider stays smooth.
    private func changeSounds(_ target: SoundTarget, _ change: (inout [SceneSound]) -> Void) {
        guard project != nil else { return }
        switch target {
        case .story:
            var sounds = project!.music.map { [$0] } ?? []
            change(&sounds)
            project!.music = sounds.last
        case .scene(let id):
            guard let index = index(of: id) else { return }
            change(&project!.scenes[index].sounds)
        }
        scheduleSave()
    }

    // MARK: Emoji

    /// The emoji being edited on the preview and in the inspector.
    var selectedStickerID: UUID?

    /// The scene under the playhead: emoji are dropped on and edited in the scene you see.
    var currentSceneIndex: Int? {
        guard isReady, let timeline, !timeline.scenes.isEmpty else { return nil }
        return timeline.sceneIndex(at: previewTime)
    }

    /// Where the playhead is inside a scene, 0…1.
    func stickerProgress(scene index: Int) -> Double {
        guard let scene = timeline?.scenes[safe: index], scene.duration > 0 else { return 0 }
        return min(max((previewTime - scene.start) / scene.duration, 0), 1)
    }

    /// A point closer to the playhead than this (about a frame) is "the point here".
    private func keyTolerance(scene index: Int) -> Double {
        0.04 / max(timeline?.scenes[safe: index]?.duration ?? 1, 0.1)
    }

    func findSticker(_ id: UUID) -> (scene: Int, sticker: SceneSticker)? {
        guard let project else { return nil }
        for (index, scene) in project.scenes.enumerated() {
            if let sticker = scene.stickers.first(where: { $0.id == id }) { return (index, sticker) }
        }
        return nil
    }

    /// The point at the playhead, if there is one.
    func stickerKeyAtPlayhead(_ id: UUID) -> Int? {
        guard let found = findSticker(id) else { return nil }
        let progress = stickerProgress(scene: found.scene)
        let tolerance = keyTolerance(scene: found.scene)
        return found.sticker.keys.firstIndex { abs($0.time - progress) <= tolerance }
    }

    /// Puts an emoji on the scene under the playhead; `position` is 0…1 of the frame, origin bottom-left.
    func addSticker(_ text: String, at position: CGPoint? = nil) {
        guard let index = currentSceneIndex, let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first
        else { return }
        var key = StickerKey(time: stickerProgress(scene: index))
        if let position { key.position = CGPoint(x: min(max(position.x, 0), 1), y: min(max(position.y, 0), 1)) }
        let sticker = SceneSticker(emoji: String(first), keys: [key])
        update(index) { $0.stickers.append(sticker) }
        selectedStickerID = sticker.id
    }

    func removeSticker(_ id: UUID) {
        guard let index = findSticker(id)?.scene else { return }
        update(index) { $0.stickers.removeAll { $0.id == id } }
        if selectedStickerID == id { selectedStickerID = nil }
    }

    func changeSticker(_ id: UUID, _ change: (inout SceneSticker) -> Void) {
        guard let index = findSticker(id)?.scene else { return }
        update(index) { scene in
            if let i = scene.stickers.firstIndex(where: { $0.id == id }) { change(&scene.stickers[i]) }
        }
    }

    /// Changes the emoji at the playhead: edits the point there, or adds one there.
    /// So "move the playhead, drag the emoji" makes an animation point by point.
    func setStickerValue(_ id: UUID, _ change: (inout StickerKey) -> Void) {
        guard let index = findSticker(id)?.scene else { return }
        let progress = stickerProgress(scene: index)
        let tolerance = keyTolerance(scene: index)
        changeSticker(id) { sticker in
            let i = sticker.keyIndex(at: progress, tolerance: tolerance)
            var key = sticker.keys[i]
            change(&key)
            key.time = sticker.keys[i].time
            sticker.setKey(key, at: i)
        }
    }

    /// Moves the whole path (every point) by `offset`, 0…1 of the frame.
    func moveStickerPath(_ id: UUID, by offset: CGVector) {
        changeSticker(id) { sticker in
            sticker.setKeys(sticker.keys.map { key in
                var key = key
                key.position.x += offset.dx
                key.position.y += offset.dy
                return key
            })
        }
    }

    func addStickerKeyAtPlayhead(_ id: UUID) {
        setStickerValue(id) { _ in }
    }

    func removeStickerKey(_ id: UUID, at keyIndex: Int) {
        changeSticker(id) { $0.removeKey(at: keyIndex) }
    }

    /// `seconds` from the scene start.
    func setStickerKeyTime(_ id: UUID, at keyIndex: Int, seconds: Double) {
        guard let found = findSticker(id), let duration = timeline?.scenes[safe: found.scene]?.duration,
              var key = found.sticker.keys[safe: keyIndex] else { return }
        key.time = seconds / max(duration, 0.1)
        changeSticker(id) { $0.setKey(key, at: keyIndex) }
    }

    /// Moves the playhead onto a point, so dragging the emoji edits that point.
    func goToStickerKey(_ id: UUID, at keyIndex: Int) {
        guard let found = findSticker(id), let scene = timeline?.scenes[safe: found.scene],
              let key = found.sticker.keys[safe: keyIndex] else { return }
        selectedStickerID = id
        previewTime = scene.start + key.time * scene.duration
    }

    func applyStickerPreset(_ preset: StickerPreset, to id: UUID) {
        changeSticker(id) { preset.apply(to: &$0) }
    }

    // MARK: Export

    func export() {
        guard canExport, let project else { return }
        stop()
        let prepared = prepared
        let settings = settings
        let formats = OutputFormat.allCases.filter { self.formats.contains($0) }
        let languages: [String?] = [nil] + project.languages.filter { code in
            project.scenes.contains { $0.translations[code] != nil }
        }
        let outputFolder = project.folderURL.appendingPathComponent("Export", isDirectory: true)

        errorMessage = nil
        exportProgress = 0
        exportTask = Task {
            defer { exportProgress = nil }
            do {
                results = try await StoryRenderer.export(project: project, prepared: prepared, formats: formats,
                                                         outputFolder: outputFolder, settings: settings,
                                                         languages: languages) { value in
                    Task { @MainActor [weak self] in
                        guard let self, self.isExporting else { return }
                        self.exportProgress = value
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    func revealResults() {
        var urls = results.flatMap { [$0.videoURL] + ($0.subtitlesURL.map { [$0] } ?? []) }
        if let credits = results.first?.creditsURL { urls.append(credits) }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }
}

/// Whose sounds: one scene's, or the music under the whole story.
enum SoundTarget: Hashable {
    case scene(UUID)
    case story
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
