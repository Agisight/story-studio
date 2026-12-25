import CoreGraphics
import Foundation

/// Carries out an agent's commands on the story. It works on values only, so every change can be
/// compared with what was before and taken back.
public struct StoryEditor: Sendable {
    /// A scene's picture, as far as the camera needs to know it.
    public struct Picture: Sendable {
        public var size: CGSize
        public var focus: CGRect?

        public init(size: CGSize, focus: CGRect?) {
            self.size = size
            self.focus = focus
        }
    }

    /// What a command did and what to show the user.
    public struct Change: Equatable, Sendable {
        public var summary: String
        public var show: Show?
        public var selectedEmoji: UUID?
    }

    public enum Show: Equatable, Sendable {
        /// The change is visible in the whole scene.
        case scene(Int)
        case sceneStart(Int)
        case sceneEnd(Int)
    }

    public var project: StoryProject
    public var settings: RenderSettings
    let pictures: [Picture]
    let context: EditContext

    /// `project` is the story as it is now; `context` is how it was when the user asked, because
    /// scene numbers and "this" mean what was on screen then.
    public init(project: StoryProject, settings: RenderSettings, pictures: [Picture], context: EditContext) {
        self.project = project
        self.settings = settings
        self.pictures = pictures
        self.context = context
    }

    /// The scene a number means, found again even if scenes were added or removed meanwhile.
    public func sceneIndex(_ number: Int?) throws -> Int {
        guard !context.project.scenes.isEmpty else { throw EditError.nothingOnScreen }
        let index = number.map { $0 - 1 } ?? context.sceneIndex
        guard let scene = context.project.scenes[safe: index] else { throw EditError.noScene(index + 1) }
        guard let current = project.scenes.firstIndex(where: { $0.id == scene.id }) else { throw EditError.sceneGone }
        return current
    }

    /// Does the command, or returns nil when it needs the app: playback, sound search, translation, undo.
    public mutating func apply(_ command: EditCommand) throws -> Change? {
        switch command {
        case .text(let number, let text, let language):
            let index = try sceneIndex(number)
            guard context.tellsWholeText(ofScene: number.map { $0 - 1 } ?? context.sceneIndex) else {
                throw EditError.textTooLong(index + 1)
            }
            // The user edits what they see: with a translation on screen, that translation.
            let language = language ?? context.shownLanguage
            if let language, language != context.language, project.languages.contains(language) {
                project.scenes[index].translations[language] = text
            } else {
                project.scenes[index].text = text
            }
            return Change(summary: "Scene \(index + 1): text", show: .scene(index))

        case .camera(let number, let edit):
            return try moveCamera(edit, scene: try sceneIndex(number))

        case .length(let number, let seconds):
            let index = try sceneIndex(number)
            project.scenes[index].duration = seconds.map { min(max($0, 1), 60) }
            let length = project.scenes[index].duration.map { "\(EditContext.short($0)) s" } ?? "automatic length"
            return Change(summary: "Scene \(index + 1): \(length)", show: .scene(index))

        case .transition(.story, let style):
            // The story's own setting, so the picker under the preview keeps working for every scene.
            settings.transition = style
            for index in project.scenes.indices { project.scenes[index].transition = nil }
            return Change(summary: "All transitions: \(style.title)")

        case .transition(.scene(let number), let style):
            let index = try sceneIndex(number)
            guard index > 0 else { throw EditError.firstSceneTransition }
            project.scenes[index].transition = style
            return Change(summary: "Scene \(index + 1): \(style.title)", show: .sceneStart(index))

        case .addEmoji(let number, let edit):
            return try addEmoji(edit, scene: try sceneIndex(number))

        case .changeEmoji(let id, let edit):
            let (scene, sticker) = try emoji(id)
            change(&project.scenes[scene].stickers[sticker], edit, progress: context.progress(inScene: scene))
            let changed = project.scenes[scene].stickers[sticker]
            return Change(summary: "\(changed.emoji) changed", show: .scene(scene), selectedEmoji: changed.id)

        case .removeEmoji(let id):
            let (scene, sticker) = try emoji(id)
            let removed = project.scenes[scene].stickers.remove(at: sticker)
            return Change(summary: "\(removed.emoji) removed", show: .scene(scene))

        case .volume(let scope, let volume):
            let volume = min(max(volume, 0), 1)
            switch scope {
            case .story:
                guard project.music != nil else { throw EditError.noSound }
                project.music?.volume = volume
                return Change(summary: "Music: \(Int((volume * 100).rounded()))%")
            case .scene(let number):
                let index = try sceneIndex(number)
                guard !project.scenes[index].sounds.isEmpty else { throw EditError.noSound }
                for sound in project.scenes[index].sounds.indices { project.scenes[index].sounds[sound].volume = volume }
                return Change(summary: "Scene \(index + 1): sound \(Int((volume * 100).rounded()))%")
            }

        case .removeSound(let scope):
            switch scope {
            case .story:
                guard project.music != nil else { throw EditError.noSound }
                project.music = nil
                return Change(summary: "Music removed")
            case .scene(let number):
                let index = try sceneIndex(number)
                guard !project.scenes[index].sounds.isEmpty else { throw EditError.noSound }
                project.scenes[index].sounds = []
                return Change(summary: "Scene \(index + 1): sounds removed")
            }

        case .look(let hero, let style):
            if let hero { project.look.hero = hero }
            if let style { project.look.style = style }
            let parts = [hero.map { "hero “\($0)”" }, style.map { "style “\($0)”" }].compactMap { $0 }
            return Change(summary: "Story pictures: " + parts.joined(separator: ", "))

        case .live, .addSound, .translate, .recolor, .draw, .drawStory, .show, .play, .stop, .undo:
            return nil
        }
    }

    // MARK: Camera

    /// Room left around the selected object, so the camera doesn't cut it.
    static let selectionPadding: CGFloat = 1.25

    private mutating func moveCamera(_ edit: CameraEdit, scene index: Int) throws -> Change {
        switch edit {
        case .pushIn, .pullOut, .automatic:
            // A framing set by hand would hide the change, so the scene goes back to the automatic one.
            project.scenes[index].framing = [:]
            let move: CameraMove? = switch edit {
            case .pushIn: .pushIn
            case .pullOut: .pullOut
            default: nil
            }
            project.scenes[index].camera = move
            return Change(summary: "Scene \(index + 1): \(move?.title.lowercased() ?? "automatic camera")",
                          show: move == .pushIn ? .sceneEnd(index) : .sceneStart(index))

        case .toSelection:
            guard let selection = context.selection, selection.sceneID == project.scenes[index].id,
                  let area = selection.area, let size = pictures[safe: index]?.size else { throw EditError.nothingPointedAt }
            for format in OutputFormat.allCases {
                project.scenes[index].framing[format] = Self.framing(closingInOn: area, imageSize: size, format: format)
            }
            return Change(summary: "Scene \(index + 1): camera to the selected place", show: .sceneEnd(index))

        case .zoom(let factor):
            guard let picture = pictures[safe: index] else { throw EditError.nothingOnScreen }
            let move = project.scenes[index].camera ?? (index.isMultiple(of: 2) ? .pushIn : .pullOut)
            var endsClose = true
            for format in OutputFormat.allCases {
                var framing = project.scenes[index].framing[format]
                    ?? CameraPlanner.automaticFraming(imageSize: picture.size, format: format, focus: picture.focus, move: move)
                // The close end of the move gets closer; the wide end keeps showing the whole scene.
                let isClose = framing.end.width <= framing.start.width
                let close = isClose ? framing.end : framing.start
                let rect = CameraPlanner.fittedRect(center: CGPoint(x: close.midX, y: close.midY),
                                                    widthFraction: close.width / factor,
                                                    imageSize: picture.size, aspect: format.aspect)
                if isClose { framing.end = rect } else { framing.start = rect }
                project.scenes[index].framing[format] = framing
                if format == context.format { endsClose = isClose }
            }
            return Change(summary: "Scene \(index + 1): camera \(factor > 1 ? "closer" : "wider")",
                          show: endsClose ? .sceneEnd(index) : .sceneStart(index))
        }
    }

    /// Starts wide and ends on `area` (0…1 of the picture) with some room around it.
    static func framing(closingInOn area: CGRect, imageSize: CGSize, format: OutputFormat) -> CameraFraming {
        let center = CGPoint(x: area.midX, y: area.midY)
        // A crop as wide as `w` is `w · imageWidth / aspect / imageHeight` high.
        let widthForHeight = area.height * format.aspect * imageSize.height / imageSize.width
        let width = max(area.width, widthForHeight) * selectionPadding
        func rect(_ width: CGFloat) -> CGRect {
            CameraPlanner.fittedRect(center: center, widthFraction: width, imageSize: imageSize, aspect: format.aspect)
        }
        return CameraFraming(start: rect(1), end: rect(width))
    }

    // MARK: Emoji

    private func emoji(_ name: String?) throws -> (scene: Int, sticker: Int) {
        let id: UUID?
        if let name {
            id = context.names.id(named: name)
        } else if let selected = context.currentSelection?.emojiID {
            id = selected
        } else {
            // Without a name it can only be the one emoji on screen.
            let onScreen = try project.scenes[sceneIndex(nil)].stickers
            id = onScreen.count == 1 ? onScreen[0].id : nil
        }
        guard let id else { throw EditError.noEmoji }
        for (scene, entry) in project.scenes.enumerated() {
            if let sticker = entry.stickers.firstIndex(where: { $0.id == id }) { return (scene, sticker) }
        }
        throw EditError.noEmoji
    }

    private mutating func addEmoji(_ edit: EmojiEdit, scene index: Int) throws -> Change {
        guard let emoji = edit.emoji else { throw EditError.noEmojiCharacter }
        var key = StickerKey()
        if let selection = context.selection, selection.sceneID == project.scenes[index].id {
            key.position = CGPoint(x: selection.frame.midX, y: selection.frame.midY)
        }
        var sticker = SceneSticker(emoji: emoji, keys: [key])
        change(&sticker, edit, progress: 0)
        project.scenes[index].stickers.append(sticker)
        return Change(summary: "Scene \(index + 1): \(emoji) added", show: .scene(index), selectedEmoji: sticker.id)
    }

    /// The whole animation changes together: "bigger" makes every point bigger, "to the left" moves the whole path.
    private func change(_ sticker: inout SceneSticker, _ edit: EmojiEdit, progress: Double) {
        if let emoji = edit.emoji { sticker.emoji = emoji }
        // A ready-made motion replaces the points, so the other changes go to the point it starts from.
        if edit.motion != nil { sticker.setKeys([sticker.resting]) }

        let now = sticker.settledValue(at: progress)
        let size = min(max(edit.size ?? now.size * (edit.scale ?? 1), 0.02), 2)
        let dx = (edit.x.map { min(max($0, 0), 1) - now.position.x } ?? 0) + (edit.dx ?? 0)
        let dy = (edit.y.map { min(max($0, 0), 1) - now.position.y } ?? 0) + (edit.dy ?? 0)
        let turn = edit.rotation.map { $0 - now.rotation } ?? 0
        let opacity = min(max(edit.opacity ?? now.opacity, 0), 1)

        sticker.setKeys(sticker.keys.map { key in
            var key = key
            key.position.x += dx
            key.position.y += dy
            key.size *= size / max(now.size, 0.001)
            key.rotation += turn
            key.opacity = min(key.opacity * opacity / max(now.opacity, 0.001), 1)
            return key
        })
        edit.motion?.apply(to: &sticker)
    }
}

/// One voice edit that can be taken back: the story before and after it. Undo returns only what the
/// edit itself changed, so work done by hand in between stays.
public struct StoryEditStep: Sendable {
    public struct State: Sendable {
        public var project: StoryProject
        public var transition: TransitionStyle
        public var shownLanguage: String?

        public init(project: StoryProject, transition: TransitionStyle, shownLanguage: String?) {
            self.project = project
            self.transition = transition
            self.shownLanguage = shownLanguage
        }
    }

    public var title: String
    public var before: State
    public var after: State

    public init(title: String, before: State, after: State) {
        self.title = title
        self.before = before
        self.after = after
    }

    public func undo(_ state: inout State) { Self.move(&state, from: after, to: before) }
    public func redo(_ state: inout State) { Self.move(&state, from: before, to: after) }

    /// True when the edit changed nothing, so there is nothing to undo.
    public var isEmpty: Bool { Self.isSame(before, after) }

    private static func move(_ now: inout State, from old: State, to new: State) {
        guard now.project.folderURL == old.project.folderURL else { return }
        shift(&now.transition, old.transition, new.transition)
        shift(&now.shownLanguage, old.shownLanguage, new.shownLanguage)
        shift(&now.project.music, old.project.music, new.project.music)
        shift(&now.project.look.hero, old.project.look.hero, new.project.look.hero)
        shift(&now.project.look.style, old.project.look.style, new.project.look.style)
        now.project.languages.removeAll { old.project.languages.contains($0) && !new.project.languages.contains($0) }
        now.project.languages += new.project.languages.filter {
            !old.project.languages.contains($0) && !now.project.languages.contains($0)
        }
        for index in now.project.scenes.indices {
            let id = now.project.scenes[index].id
            guard let old = old.project.scenes.first(where: { $0.id == id }),
                  let new = new.project.scenes.first(where: { $0.id == id }) else { continue }
            move(&now.project.scenes[index], from: old, to: new)
        }
    }

    private static func move(_ now: inout StoryScene, from old: StoryScene, to new: StoryScene) {
        shift(&now.text, old.text, new.text)
        shift(&now.duration, old.duration, new.duration)
        shift(&now.transition, old.transition, new.transition)
        shift(&now.camera, old.camera, new.camera)
        shift(&now.framing, old.framing, new.framing)
        shift(&now.isLive, old.isLive, new.isLive)
        for language in Set(old.translations.keys).union(new.translations.keys) {
            shift(&now.translations[language], old.translations[language], new.translations[language])
        }
        shift(&now.stickers, old.stickers, new.stickers)
        shift(&now.sounds, old.sounds, new.sounds)
        shift(&now.imageURL, old.imageURL, new.imageURL)
        shift(&now.isPlaceholder, old.isPlaceholder, new.isPlaceholder)
        // A repainted picture stays among the variants after undo, to pick again by hand.
        now.variants += new.variants.filter { !now.variants.contains($0) }
    }

    /// Changes a value back only while it is still what the edit made of it.
    private static func shift<Value: Equatable>(_ now: inout Value, _ old: Value, _ new: Value) {
        if old != new, now == old { now = new }
    }

    /// Lists are compared item by item: an item the edit added goes away even if it was moved since.
    private static func shift<Item: Identifiable & Equatable>(_ now: inout [Item], _ old: [Item], _ new: [Item]) {
        guard old != new else { return }
        now.removeAll { item in old.contains { $0.id == item.id } && !new.contains { $0.id == item.id } }
        for (position, item) in new.enumerated() {
            if let index = now.firstIndex(where: { $0.id == item.id }) {
                if let previous = old.first(where: { $0.id == item.id }) { shift(&now[index], previous, item) }
            } else if !old.contains(where: { $0.id == item.id }) {
                now.insert(item, at: min(position, now.count))
            }
        }
    }

    private static func isSame(_ a: State, _ b: State) -> Bool {
        a.transition == b.transition && a.shownLanguage == b.shownLanguage
            && a.project.music == b.project.music && a.project.look == b.project.look && a.project.languages == b.project.languages
            && zip(a.project.scenes, b.project.scenes).allSatisfy { a, b in
                a.id == b.id && a.text == b.text && a.duration == b.duration && a.transition == b.transition
                    && a.camera == b.camera && a.framing == b.framing && a.isLive == b.isLive
                    && a.translations == b.translations && a.stickers == b.stickers && a.sounds == b.sounds
                    && a.imageURL == b.imageURL && a.variants == b.variants
            }
    }
}
