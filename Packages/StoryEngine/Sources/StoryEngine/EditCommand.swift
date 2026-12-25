import CoreGraphics
import Foundation

/// What a command is about: one scene (numbers start at 1, like in the app; nil is the scene on screen)
/// or the whole story.
public enum EditScope: Equatable, Sendable {
    case scene(Int?)
    case story
}

/// How the camera should move.
public enum CameraEdit: Equatable, Sendable {
    case pushIn
    case pullOut
    /// Back to the move the app picks by itself.
    case automatic
    /// Ends on what the user pointed at.
    case toSelection
    /// Above 1 gets closer, below 1 shows more.
    case zoom(Double)
}

/// Changes to an emoji. Only the values that are set change; the emoji keeps its animation points.
public struct EmojiEdit: Equatable, Sendable {
    public var emoji: String?
    /// Where it should be at the playhead: 0…1 of the frame from the bottom-left.
    public var x: Double?
    public var y: Double?
    /// Moves it by a part of the frame.
    public var dx: Double?
    public var dy: Double?
    /// Fraction of the frame's shorter side.
    public var size: Double?
    /// Multiplies the size.
    public var scale: Double?
    /// Degrees, clockwise.
    public var rotation: Double?
    public var opacity: Double?
    public var motion: StickerPreset?

    public init(emoji: String? = nil, x: Double? = nil, y: Double? = nil, dx: Double? = nil, dy: Double? = nil,
                size: Double? = nil, scale: Double? = nil, rotation: Double? = nil, opacity: Double? = nil,
                motion: StickerPreset? = nil) {
        self.emoji = emoji
        self.x = x
        self.y = y
        self.dx = dx
        self.dy = dy
        self.size = size
        self.scale = scale
        self.rotation = rotation
        self.opacity = opacity
        self.motion = motion
    }
}

/// One change to the story, the way a voice agent (a language model) asks for it. An agent can do
/// nothing else: whatever isn't one of these is ignored.
public enum EditCommand: Equatable, Sendable {
    case text(scene: Int?, text: String, language: String?)
    case camera(scene: Int?, CameraEdit)
    case live(scene: Int?, on: Bool)
    /// nil seconds: automatic length.
    case length(scene: Int?, seconds: Double?)
    case transition(EditScope, TransitionStyle)
    case addEmoji(scene: Int?, EmojiEdit)
    /// `id` is the short name from the agent's view of the story ("e1"); nil is the selected emoji.
    case changeEmoji(id: String?, EmojiEdit)
    case removeEmoji(id: String?)
    /// Finds a sound in the open libraries and puts it under the scene or the story.
    case addSound(EditScope, query: String, volume: Double?)
    case volume(EditScope, Double)
    case removeSound(EditScope)
    /// Adds a language to the story (translated on this Mac) and shows it.
    case translate(String)
    /// Repaints what is selected in the picture, keeping its folds and shadows. The new picture is a new variant.
    case recolor(PaintColor)
    /// Opens Apple's Image Playground window filled in with an English description of the picture.
    /// `keep`: change the scene's picture ("add a hood") instead of drawing a new one.
    /// The person confirms the result there; it becomes a new variant.
    case draw(scene: Int?, prompt: String, keep: Bool)
    /// Draws scene after scene with the same hero and style. `prompts` are the agent's descriptions
    /// by scene number; a scene without one is drawn from its text. `onlyMissing`: only scenes without a picture.
    case drawStory(prompts: [Int: String], onlyMissing: Bool)
    /// The hero and style every picture of the story shares. Only the values that are set change.
    case look(hero: String?, style: String?)
    case show(scene: Int)
    case play
    case stop
    case undo
}

/// An agent's answer: a sentence for the user and the edits to make.
public struct EditPlan: Equatable, Sendable {
    public var say: String
    public var commands: [EditCommand]
    /// Edits that couldn't be understood, as the agent wrote them.
    public var skipped: [String]

    public init(say: String = "", commands: [EditCommand] = [], skipped: [String] = []) {
        self.say = say
        self.commands = commands
        self.skipped = skipped
    }

    /// Reads the agent's answer. Small models wrap JSON in prose or code fences, leave a comma too many
    /// or write numbers as text, so reading is forgiving. An answer without any JSON is just something to say.
    public static func parse(_ output: String) throws -> EditPlan {
        var text = output
        if let end = text.range(of: "</think>", options: .backwards) { text = String(text[end.upperBound...]) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let open = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else {
            guard !text.isEmpty else { throw EditError.unreadableAnswer }
            return EditPlan(say: text)
        }
        let close: Character = text[open] == "{" ? "}" : "]"
        guard let end = text.lastIndex(of: close), open < end else { throw EditError.unreadableAnswer }
        let json = String(text[open...end])
        guard let value = JSONValue(json) ?? JSONValue(withoutTrailingCommas(json)) else { throw EditError.unreadableAnswer }
        return EditPlan(value)
    }

    /// The arguments of the `edit_story` tool, or the whole answer: `{"say": …, "edits": […]}`,
    /// a bare list of edits, or one edit.
    public init(_ value: JSONValue) {
        self.init()
        let edits: [JSONValue]
        switch value {
        case .array(let list):
            edits = list
        case .object(let fields):
            say = (fields["say"] ?? fields["message"])?.string ?? ""
            if let list = (fields["edits"] ?? fields["commands"])?.array {
                edits = list
            } else {
                edits = fields["do"] == nil ? [] : [value]
            }
        default:
            edits = []
        }
        for edit in edits {
            if let command = EditCommand(edit) {
                commands.append(command)
            } else {
                skipped.append(edit.description)
            }
        }
    }

    private static func withoutTrailingCommas(_ json: String) -> String {
        json.replacingOccurrences(of: #",\s*([}\]])"#, with: "$1", options: .regularExpression)
    }
}

public enum EditError: LocalizedError, Equatable {
    case unreadableAnswer
    case noScene(Int)
    case sceneGone
    case nothingOnScreen
    case nothingPointedAt
    case noEmoji
    case noEmojiCharacter
    case textTooLong(Int)
    case firstSceneTransition
    case noSound
    case nothingFound(String)
    case noPart
    case unknownColour(String)
    case pictureUnreadable

    public var errorDescription: String? {
        switch self {
        case .unreadableAnswer: "The agent's answer couldn't be read. Say it again, maybe in other words."
        case .noScene(let number): "There is no scene \(number)."
        case .sceneGone: "That scene was deleted meanwhile."
        case .nothingOnScreen: "Open a story first."
        case .nothingPointedAt: "Click or circle something on the preview first."
        case .noEmoji: "There is no such emoji. Click one on the preview first."
        case .noEmojiCharacter: "The agent didn't say which emoji to add."
        case .textTooLong(let number): "The text of scene \(number) is long. Go to that scene and ask again."
        case .firstSceneTransition: "The first scene has no transition: nothing comes before it."
        case .noSound: "There is no sound to change here."
        case .nothingFound(let query): "No free sound was found for “\(query)”."
        case .noPart: "Click the part of the picture to repaint first, for example the cloak."
        case .unknownColour(let name): "“\(name)” isn't a colour the app knows."
        case .pictureUnreadable: "The scene's picture couldn't be read or saved."
        }
    }
}

// MARK: - Reading commands

extension EditCommand {
    /// One object of the "edits" list, e.g. `{"do": "camera", "scene": 2, "move": "in"}`.
    init?(_ value: JSONValue) {
        guard case .object(let fields) = value,
              let name = (fields["do"] ?? fields["type"] ?? fields["command"])?.string else { return nil }

        // 0, "all" and "story" are the whole story; a missing scene is the one on screen.
        let target = fields["scene"] ?? fields["target"]
        let scope: EditScope
        if let word = target?.string?.lowercased(), ["all", "story", "whole story", "0"].contains(word) {
            scope = .story
        } else {
            scope = .scene(target?.int)
        }
        let scene: Int? = if case .scene(let number) = scope { number } else { nil }

        switch Self.simplified(name) {
        case "text", "settext":
            guard let text = fields["text"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { return nil }
            self = .text(scene: scene, text: text, language: fields["language"]?.string)
        case "camera":
            guard let camera = CameraEdit(fields) else { return nil }
            self = .camera(scene: scene, camera)
        case "live", "livingpicture":
            self = .live(scene: scene, on: fields["on"]?.bool ?? true)
        case "length", "duration", "setlength":
            let seconds = (fields["seconds"] ?? fields["length"] ?? fields["duration"])?.double
            self = .length(scene: scene, seconds: seconds.flatMap { $0 > 0 ? $0 : nil })
        case "transition":
            guard let style = fields["style"]?.string.flatMap(TransitionStyle.init(spoken:)) else { return nil }
            self = .transition(scope, style)
        case "addemoji":
            self = .addEmoji(scene: scene, EmojiEdit(fields))
        case "changeemoji", "editemoji", "emoji":
            self = .changeEmoji(id: fields["id"]?.string, EmojiEdit(fields))
        case "removeemoji", "deleteemoji":
            self = .removeEmoji(id: fields["id"]?.string)
        case "addsound", "addmusic":
            guard let query = (fields["query"] ?? fields["sound"])?.string?
                .trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty else { return nil }
            self = .addSound(Self.simplified(name) == "addmusic" ? .story : scope, query: query,
                             volume: fields["volume"]?.double)
        case "volume", "setvolume":
            guard let volume = (fields["volume"] ?? fields["value"])?.double else { return nil }
            self = .volume(scope, volume)
        case "removesound", "deletesound", "removemusic":
            self = .removeSound(Self.simplified(name) == "removemusic" ? .story : scope)
        case "translate", "showlanguage":
            guard let language = fields["language"]?.string, !language.isEmpty else { return nil }
            self = .translate(language)
        case "recolor", "recolour", "paint", "color", "colour", "repaint":
            guard let name = (fields["color"] ?? fields["colour"] ?? fields["to"])?.string,
                  let colour = PaintColor(spoken: name) else { return nil }
            self = .recolor(colour)
        case "draw", "redraw", "picture", "drawpicture", "editpicture", "changepicture":
            guard let prompt = (fields["prompt"] ?? fields["picture"] ?? fields["description"])?.string?.trimmed,
                  !prompt.isEmpty else { return nil }
            if scope == .story {
                self = .drawStory(prompts: [:], onlyMissing: false)
                return
            }
            let editing = ["editpicture", "changepicture"].contains(Self.simplified(name))
            self = .draw(scene: scene, prompt: prompt, keep: fields["keep"]?.bool ?? editing)
        case "drawstory", "drawall", "drawscenes", "drawmissing":
            var prompts: [Int: String] = [:]
            for entry in fields["scenes"]?.array ?? [] {
                guard let number = (entry["scene"] ?? entry["number"])?.int, number > 0,
                      let prompt = (entry["prompt"] ?? entry["picture"])?.string?.trimmed, !prompt.isEmpty else { continue }
                prompts[number] = prompt
            }
            self = .drawStory(prompts: prompts,
                              onlyMissing: fields["missing"]?.bool ?? (Self.simplified(name) == "drawmissing"))
        case "look", "hero", "style", "setlook", "sethero", "setstyle":
            let hero = (fields["hero"] ?? (Self.simplified(name).hasSuffix("hero") ? fields["text"] : nil))?.string?.trimmed
            let style = (fields["art"] ?? fields["style"] ?? (Self.simplified(name).hasSuffix("style") ? fields["text"] : nil))?.string?.trimmed
            guard hero != nil || style != nil else { return nil }
            self = .look(hero: hero, style: style)
        case "show", "goto", "go":
            guard let scene else { return nil }
            self = .show(scene: scene)
        case "play": self = .play
        case "stop", "pause": self = .stop
        case "undo": self = .undo
        default: return nil
        }
    }

    /// "add_emoji", "Add Emoji" and "add-emoji" are the same word.
    static func simplified(_ name: String) -> String {
        name.lowercased().filter(\.isLetter)
    }

    /// "Сделай красным", "make it blue", "в зелёный": a short phrase with a colour in it repaints the selected
    /// part at once, without a language model. Longer phrases go to the agent.
    public static func quickPaint(_ phrase: String) -> EditCommand? {
        let words = phrase.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        guard (1...5).contains(words.count) else { return nil }
        let filler: Set<String> = [
            "сделай", "сделать", "сделайте", "перекрась", "перекрасить", "покрась", "покрасить", "раскрась", "закрась",
            "в", "его", "её", "ее", "это", "эту", "этот", "пусть", "будет", "станет", "цвет", "цвета", "пожалуйста",
            "make", "it", "this", "paint", "color", "colour", "recolor", "recolour", "turn", "to", "please", "the",
            "тёмно", "темно", "dark", "light",
        ]
        let rest = words.filter { !filler.contains($0) }
        guard rest.count == 1 else { return nil }
        // "dark red", "тёмно-синий" stay together.
        let shade = words.first { ["тёмно", "темно"].contains($0) }.map { _ in "тёмно" }
            ?? words.first { ["dark", "light"].contains($0) }.map { $0 + " " }
        let name = (shade ?? "") + rest[0]
        guard let colour = PaintColor(spoken: name) ?? PaintColor(spoken: rest[0]) else { return nil }
        return .recolor(colour)
    }

    /// Commands that need no language model: the whole phrase is one of these words, so "undo" is instant
    /// and works without the internet.
    public static func quick(_ phrase: String) -> EditCommand? {
        let words = phrase.lowercased()
            .components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        switch words {
        case "undo", "undo that", "undo it", "go back",
             "отмени", "отмена", "отменить", "отмени это", "верни", "верни как было", "верни обратно": return .undo
        case "play", "воспроизведи", "запусти", "проиграй", "играй", "смотреть": return .play
        case "stop", "pause", "стоп", "пауза", "останови", "остановись": return .stop
        default: return nil
        }
    }
}

extension CameraEdit {
    init?(_ fields: [String: JSONValue]) {
        if let zoom = fields["zoom"]?.double, zoom > 0, zoom != 1 {
            self = .zoom(zoom)
            return
        }
        switch EditCommand.simplified(fields["move"]?.string ?? "") {
        case "in", "pushin", "closer": self = .pushIn
        case "out", "pullout", "wider": self = .pullOut
        case "selection", "selected", "toselection", "here": self = .toSelection
        case "auto", "automatic", "reset": self = .automatic
        default: return nil
        }
    }
}

extension EmojiEdit {
    init(_ fields: [String: JSONValue]) {
        self.init(emoji: fields["emoji"]?.string.flatMap { $0.first.map(String.init) },
                  x: fields["x"]?.double, y: fields["y"]?.double, dx: fields["dx"]?.double, dy: fields["dy"]?.double,
                  size: fields["size"]?.double, scale: fields["scale"]?.double,
                  rotation: fields["rotation"]?.double, opacity: fields["opacity"]?.double,
                  motion: fields["motion"]?.string.flatMap(StickerPreset.init(spoken:)))
    }
}

extension StickerPreset {
    init?(spoken name: String) {
        let word = EditCommand.simplified(name)
        guard let preset = Self.allCases.first(where: { $0.rawValue.lowercased() == word }) ?? {
            switch word {
            case "pop": StickerPreset.popIn
            case "float", "fly", "flyacross": .floatAcross
            case "fade", "fadein", "fadeout": .fadeInOut
            case "rotate": .spin
            case "none", "stop": .still
            default: nil
            }
        }() else { return nil }
        self = preset
    }
}

extension TransitionStyle {
    init?(spoken name: String) {
        switch EditCommand.simplified(name) {
        case "crossfade", "dissolve": self = .crossfade
        case "fadeblack", "fadethroughblack", "fadetoblack", "black": self = .fadeBlack
        case "push", "slide": self = .push
        case "cut", "none": self = .cut
        default: return nil
        }
    }
}

// MARK: - JSON

/// Any JSON value. Models aren't strict about types, so numbers are read from text and the other way round.
public enum JSONValue: Codable, Equatable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    public init?(_ json: String) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) else { return nil }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // 24000, not 24000.0: some servers want whole numbers for integer fields.
            if let whole = Int(exactly: value) { try container.encode(whole) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Compact JSON text.
    public var description: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let fields) = self { return fields[key] }
        return nil
    }

    public var string: String? {
        switch self {
        case .string(let value): value
        case .number: description
        default: nil
        }
    }

    public var double: Double? {
        switch self {
        case .number(let value): value
        case .string(let value):
            Double(value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
        default: nil
        }
    }

    /// Whole numbers only, so "scene": 1.5 is no scene at all.
    public var int: Int? { double.flatMap { Int(exactly: $0) } }

    public var bool: Bool? {
        switch self {
        case .bool(let value): value
        case .number(let value): value != 0
        case .string(let value): ["true", "yes", "on"].contains(value.lowercased())
        default: nil
        }
    }

    public var array: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

extension JSONValue: ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByFloatLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { $1 }))
    }
}
