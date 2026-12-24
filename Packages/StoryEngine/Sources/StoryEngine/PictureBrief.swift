import CoreGraphics
import Foundation

/// What every picture of a story shares, so the hero and the look change less from scene to scene.
/// Written in English, because that is what Image Playground reads best.
public struct StoryLook: Codable, Equatable, Sendable {
    /// The main character, the same words in every scene: "a small red fox with a green scarf".
    public var hero: String
    /// How every picture looks: "soft watercolor, warm evening light".
    public var style: String

    public init(hero: String = "", style: String = "") {
        self.hero = hero
        self.style = style
    }

    public var isEmpty: Bool { hero.isBlank && style.isBlank }
}

/// One picture to draw in Apple's Image Playground window: what it shows, the story's hero and style,
/// the picture to build on and the frame it should fit. The window opens filled in with it and
/// the person confirms the result there.
public struct PictureBrief: Equatable, Sendable, Identifiable {
    /// What Image Playground is given, in the order it is given.
    public enum Concept: Equatable, Sendable {
        /// A short phrase, used as written.
        case text(String)
        /// A longer description that Image Playground picks the ideas out of.
        case extracted(String, title: String?)

        public var words: String {
            switch self {
            case .text(let text), .extracted(let text, _): text
            }
        }
    }

    /// What to do with `source`.
    public enum Strategy: Equatable, Sendable {
        /// Image Playground decides.
        case automatic
        /// Change the picture that is there.
        case edit
        /// Draw a new one; the source only gives ideas.
        case new
    }

    public var id = UUID()
    public var sceneID: UUID
    /// Scene number from 1, for the person.
    public var sceneNumber: Int
    /// What the picture shows, in English.
    public var prompt: String
    public var look: StoryLook
    /// The story's title, gives Image Playground some context.
    public var title: String?
    /// The scene's picture to build on ("add a hood"), nil for a new picture.
    public var source: URL?
    public var strategy: Strategy
    /// The output frame in pixels; Image Playground picks the size closest to it.
    public var frame: CGSize
    /// Pictures drawn together ("draw the whole story") are taken back together.
    public var batch: UUID?
    /// What undo calls this picture; nil when it was drawn by hand from the scene's buttons.
    public var undoTitle: String?

    public init(sceneID: UUID, sceneNumber: Int, prompt: String, look: StoryLook = StoryLook(), title: String? = nil,
                source: URL? = nil, strategy: Strategy = .automatic, frame: CGSize, batch: UUID? = nil, undoTitle: String? = nil) {
        self.sceneID = sceneID
        self.sceneNumber = sceneNumber
        self.prompt = prompt
        self.look = look
        self.title = title
        self.source = source
        self.strategy = source == nil ? .new : strategy
        self.frame = frame
        self.batch = batch
        self.undoTitle = undoTitle
    }

    /// Phrases longer than this go in as a description to pick ideas from, not as one idea.
    static let shortPhraseWords = 12

    /// The prompt, then the hero (unless the prompt already describes them), then the style.
    public var concepts: [Concept] {
        var concepts: [Concept] = []
        let prompt = prompt.trimmed
        if !prompt.isEmpty {
            concepts.append(prompt.wordCount > Self.shortPhraseWords ? .extracted(prompt, title: title) : .text(prompt))
        }
        let hero = look.hero.trimmed
        if !hero.isEmpty, !prompt.lowercased().contains(hero.lowercased()) {
            concepts.append(hero.wordCount > Self.shortPhraseWords ? .extracted(hero, title: nil) : .text(hero))
        }
        let style = look.style.trimmed
        if !style.isEmpty { concepts.append(.text(style)) }
        return concepts
    }

    /// The whole description in one line, for the person and the agent.
    public var summary: String {
        concepts.map(\.words).joined(separator: " · ")
    }
}

/// A queue of pictures that open in Apple's window one after another. It holds no UI: the app shows
/// the window for `current` and reports back what happened to it.
public struct PictureQueue: Equatable, Sendable {
    public private(set) var waiting: [PictureBrief] = []
    public private(set) var current: PictureBrief?
    /// The person closed the window without a picture: the rest waits until they go on or stop.
    public private(set) var isPaused = false
    public private(set) var drawn = 0
    public private(set) var skipped = 0
    public private(set) var total = 0

    public init() {}

    public var isActive: Bool { current != nil || !waiting.isEmpty }
    /// 1-based position of the picture on screen, for "3 of 6".
    public var position: Int { drawn + skipped + (current == nil ? 0 : 1) }

    public func contains(scene id: UUID) -> Bool {
        current?.sceneID == id || waiting.contains { $0.sceneID == id }
    }

    /// Adds pictures to draw. A scene already waiting gets the newer request instead.
    public mutating func add(_ briefs: [PictureBrief]) {
        if !isActive { (drawn, skipped, total, isPaused) = (0, 0, 0, false) }
        for brief in briefs {
            if let index = waiting.firstIndex(where: { $0.sceneID == brief.sceneID }) {
                waiting[index] = brief
            } else {
                waiting.append(brief)
                total += 1
            }
        }
        if current == nil, !isPaused { advance() }
    }

    /// The picture for `current` came back; the next one opens.
    @discardableResult
    public mutating func finish() -> PictureBrief? {
        guard let done = current else { return nil }
        drawn += 1
        current = nil
        advance()
        return done
    }

    /// The window was closed without a picture. With more to draw, the queue waits for the person.
    public mutating func cancelCurrent() {
        guard current != nil else { return }
        skipped += 1
        current = nil
        if waiting.isEmpty { reset() } else { isPaused = true }
    }

    public mutating func resume() {
        guard isPaused else { return }
        isPaused = false
        advance()
    }

    public mutating func stop() { reset() }

    /// A scene that was deleted takes its pictures with it.
    public mutating func remove(scene id: UUID) {
        let before = waiting.count
        waiting.removeAll { $0.sceneID == id }
        total -= before - waiting.count
        if current?.sceneID == id {
            current = nil
            total -= 1
            advance()
        }
    }

    private mutating func advance() {
        guard current == nil, !waiting.isEmpty else {
            if current == nil, waiting.isEmpty { reset(keepingCounts: true) }
            return
        }
        current = waiting.removeFirst()
    }

    private mutating func reset(keepingCounts: Bool = false) {
        waiting = []
        current = nil
        isPaused = false
        if !keepingCounts { (drawn, skipped, total) = (0, 0, 0) }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var isBlank: Bool { trimmed.isEmpty }
    var wordCount: Int { split(whereSeparator: { $0.isWhitespace }).count }
}
