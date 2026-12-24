import CoreGraphics
import Foundation

/// What the user pointed at on the preview: a click or a circled area, and what is there.
public struct EditSelection: Equatable, Sendable {
    public var sceneID: UUID
    /// The emoji that was clicked, if any.
    public var emojiID: UUID?
    /// The clicked point (empty rect) or circled area in the output frame, 0…1 from the bottom-left.
    public var frame: CGRect
    /// The same place, or the object found there, in the scene's picture, 0…1 from the bottom-left.
    public var area: CGRect?
    /// What Vision sees there: "fox", "animal".
    public var labels: [String]
    /// The outline of the clicked part (a cloak) or object, in the scene's picture, when it is known.
    public var mask: PartMask?

    public init(sceneID: UUID, emojiID: UUID? = nil, frame: CGRect, area: CGRect? = nil, labels: [String] = [],
                mask: PartMask? = nil) {
        self.sceneID = sceneID
        self.emojiID = emojiID
        self.frame = frame
        self.area = area
        self.labels = labels
        self.mask = mask
    }
}

/// Short names for emoji ("e1", "e2"), so a language model doesn't have to copy long identifiers.
/// A name stays with its emoji for as long as the app runs, whatever is added or removed.
public struct EmojiNames: Equatable, Sendable {
    private var names: [UUID: String] = [:]

    public init() {}

    public mutating func update(for project: StoryProject) {
        for sticker in project.scenes.flatMap(\.stickers) where names[sticker.id] == nil {
            names[sticker.id] = "e\(names.count + 1)"
        }
    }

    public func name(of id: UUID) -> String? { names[id] }

    public func id(named name: String) -> UUID? {
        names.first { $0.value == name.lowercased() }?.key
    }
}

/// Everything an agent is told about the story when the user asks for a change. Only text: no picture
/// leaves the Mac.
public struct EditContext: Sendable {
    public var project: StoryProject
    public var timeline: Timeline
    /// The playhead, in seconds.
    public var time: Double
    public var format: OutputFormat
    /// The story's own language and the one shown in the preview (nil: the same).
    public var language: String
    public var shownLanguage: String?
    public var selection: EditSelection?
    public var names: EmojiNames
    /// The last requests and answers, oldest first, so "even bigger" makes sense.
    public var history: [String]

    public init(project: StoryProject, timeline: Timeline, time: Double, format: OutputFormat, language: String,
                shownLanguage: String? = nil, selection: EditSelection? = nil, names: EmojiNames, history: [String] = []) {
        self.project = project
        self.timeline = timeline
        self.time = time
        self.format = format
        self.language = language
        self.shownLanguage = shownLanguage
        self.selection = selection
        self.names = names
        self.history = history
    }

    public var sceneIndex: Int { timeline.sceneIndex(at: time) }

    /// Where the playhead is inside a scene, 0…1.
    public func progress(inScene index: Int) -> Double {
        guard timeline.scenes.indices.contains(index), timeline.scenes[index].duration > 0 else { return 0 }
        let scene = timeline.scenes[index]
        return min(max((time - scene.start) / scene.duration, 0), 1)
    }

    /// The selection, if it belongs to the scene on screen.
    public var currentSelection: EditSelection? {
        guard let selection, project.scenes[safe: sceneIndex]?.id == selection.sceneID else { return nil }
        return selection
    }

    /// The story as the agent reads it.
    public var summary: String {
        var lines = [
            "Story “\(project.title)”, \(project.scenes.count) scenes, text language: \(language)"
                + (project.languages.isEmpty ? "" : ", also in: \(project.languages.joined(separator: ", "))")
                + (shownLanguage.map { ", shown now: \($0)" } ?? "")
                + (project.music.map { ", music: “\($0.credit.title)” volume \(Self.short($0.volume))" } ?? ""),
            "On screen: scene \(sceneIndex + 1)",
            "Selected: " + selectedLine,
            "Scenes:",
        ]
        for (index, scene) in project.scenes.enumerated() {
            lines.append(line(for: scene, at: index))
        }
        if !history.isEmpty {
            lines.append("Before this:")
            lines += history
        }
        return lines.joined(separator: "\n")
    }

    private var selectedLine: String {
        guard let selection = currentSelection else { return "nothing" }
        if let id = selection.emojiID, let sticker = project.scenes[safe: sceneIndex]?.stickers.first(where: { $0.id == id }) {
            return "emoji \(describe(sticker, scene: sceneIndex))"
        }
        let frame = selection.frame
        var line = selection.mask == nil
            ? "a place in the picture at x \(Self.short(frame.midX)), y \(Self.short(frame.midY))"
            : "a part of the picture (its outline is known, so it can be recolored) at x \(Self.short(frame.midX)), y \(Self.short(frame.midY))"
        if !selection.labels.isEmpty { line += ", looks like: \(selection.labels.joined(separator: ", "))" }
        return line
    }

    private func line(for scene: StoryScene, at index: Int) -> String {
        let timing = timeline.scenes[safe: index]
        var parts = ["\(index + 1). “\(told(scene.text, scene: index))”"]
        if let shownLanguage, let translation = scene.translations[shownLanguage] {
            parts.append("\(shownLanguage): “\(told(translation, scene: index))”")
        }
        if let timing {
            parts.append("\(Self.short(timing.duration)) s" + (scene.duration == nil ? " automatic" : ""))
            let isManual = !scene.framing.isEmpty
            parts.append("camera " + (isManual ? "framed by hand" : timing.camera.rawValue))
            if index > 0 { parts.append("transition \(timing.transition.rawValue)") }
        }
        if scene.isLive { parts.append("living picture on") }
        if !scene.stickers.isEmpty {
            parts.append("emoji: " + scene.stickers.map { describe($0, scene: index) }.joined(separator: "; "))
        }
        if !scene.sounds.isEmpty {
            parts.append("sounds: " + scene.sounds.map { "“\($0.credit.title)” volume \(Self.short($0.volume))" }
                .joined(separator: "; "))
        }
        return parts.joined(separator: " | ")
    }

    private func describe(_ sticker: SceneSticker, scene: Int) -> String {
        let value = sticker.settledValue(at: progress(inScene: scene))
        return "\(names.name(of: sticker.id) ?? "e?") \(sticker.emoji) at x \(Self.short(value.position.x)), "
            + "y \(Self.short(value.position.y)), size \(Self.short(value.size))"
    }

    /// Texts longer than this are cut unless their scene is on screen: the start is enough to recognize
    /// a scene, and a model on this Mac reads slowly.
    static let textLimit = 400

    /// False when the agent saw only the start of the scene's text, so it can't rewrite it.
    func tellsWholeText(ofScene index: Int) -> Bool {
        guard index != sceneIndex, let scene = project.scenes[safe: index] else { return true }
        return ([scene.text] + scene.translations.values).allSatisfy { $0.count <= Self.textLimit }
    }

    private func told(_ text: String, scene index: Int) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return index == sceneIndex || line.count <= Self.textLimit ? line : line.prefix(Self.textLimit) + "…"
    }

    static func short(_ value: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value) }
    static func short(_ value: CGFloat) -> String { short(Double(value)) }
}

/// How agents are told to work. The same rules go to the model on this Mac and to the cloud ones.
public enum EditPrompt {
    /// The commands, shared by the written agents and the live voice tools.
    public static let commands = """
        {"do":"text","scene":2,"text":"..."} new subtitle text for the scene, in the language the text already has
        {"do":"camera","move":"in"} camera moves closer; "out" moves away; "selection" ends close on what the user selected in the picture; "auto" undoes camera changes
        {"do":"camera","zoom":1.3} camera gets closer; below 1 shows more
        {"do":"live","on":true} the picture gently moves by itself, "on":false stops it
        {"do":"length","seconds":6} how long the scene lasts; "seconds":0 is automatic
        {"do":"transition","style":"crossfade"} into the scene: crossfade, fade-black, push, cut
        {"do":"add_emoji","emoji":"🦊","x":0.5,"y":0.5,"size":0.25,"motion":"bounce"} motion: still, pop_in, bounce, float_across, spin, fade
        {"do":"change_emoji","id":"e1","scale":1.5} also x, y (new place), dx, dy (move by), rotation (degrees), opacity (0 to 1), motion, emoji (another one)
        {"do":"remove_emoji","id":"e1"}
        {"do":"add_sound","query":"heavy rain","volume":0.8} finds a free sound; query is 1 to 3 English words; with "scene":0 it is music for the whole story
        {"do":"volume","volume":0.3} loudness of the scene's sounds, 0 to 1
        {"do":"remove_sound"}
        {"do":"translate","language":"de"} adds a language to the story and shows it
        {"do":"recolor","color":"red"} repaints the selected part of the picture (clothes, hair, an object), keeping folds and shadows; color is an English name (red, dark red, orange, yellow, gold, green, dark green, light green, teal, blue, light blue, navy, purple, violet, pink, brown, beige, white, gray, black) or a hex code like "#8a2be2"
        {"do":"show","scene":3} go to a scene; {"do":"play"}; {"do":"stop"}; {"do":"undo"} takes back the last change
        """

    static let rules = """
        - "scene" is a scene number. Leave it out for the scene on screen. "scene":0 is the whole story (for transition and sounds).
        - "this", "it", "here" mean what is Selected; if nothing is selected, the scene on screen. A selected place in the picture is made bigger with the camera ("move":"selection"), a selected emoji with "scale".
        - x goes from 0 (left) to 1 (right), y from 0 (bottom) to 1 (top). To put something at the selected place, copy its x and y.
        - Only "recolor" changes the picture itself, and only what is Selected. The app can't draw new things into a picture, remove them or change their shape: say so. If nothing is selected, ask the user to click the part first.
        - Do only what was asked, with as few edits as possible.
        """

    public static let instructions = """
        You edit an illustrated video story. The user says in any language what to change. Speech recognition can mishear words: go by the sense.
        Answer with JSON only, in exactly this shape:
        {"say":"...","edits":[...]}
        "say" is one short sentence in the user's language: what you changed. If the request is unclear or can't be done with these edits, "say" asks or explains and "edits" is [].
        Possible edits:
        \(commands)
        Rules:
        \(rules)
        Example. Selected: emoji e1 🦊. The user says: сделай это побольше и пусть прыгает
        {"say":"Лиса стала больше и прыгает.","edits":[{"do":"change_emoji","id":"e1","scale":1.5,"motion":"bounce"}]}
        Example. Selected: a place in the picture. The user says: zoom in here
        {"say":"The camera now moves in on that spot.","edits":[{"do":"camera","move":"selection"}]}
        Example. Selected: a part of the picture, looks like: cloak. The user says: перекрась плащ в бордовый
        {"say":"Плащ теперь бордовый.","edits":[{"do":"recolor","color":"dark red"}]}
        """

    /// The user's request together with what is on screen.
    public static func request(_ phrase: String, context: EditContext) -> String {
        "\(context.summary)\n\nThe user says: \(phrase)"
    }
}
