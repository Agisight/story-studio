import CoreGraphics
import Foundation

/// Reads a story folder.
///
/// Two layouts are supported:
/// 1. `scenes.json` with an explicit list of scenes (see README).
/// 2. Just images, sorted by name. Each image takes its text from a `.txt` file
///    with the same name (`01.jpg` + `01.txt`), or from the matching paragraph
///    of `story.txt` (paragraphs separated by an empty line).
public enum StoryLoader {
    public static let imageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp", "bmp", "gif",
    ]
    public static let manifestName = "scenes.json"

    public static func load(folder: URL) throws -> StoryProject {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw StoryError.folderNotFound(folder)
        }

        let manifestURL = folder.appendingPathComponent(manifestName)
        if fm.fileExists(atPath: manifestURL.path) {
            return try loadManifest(at: manifestURL, folder: folder)
        }

        let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                               options: [.skipsHiddenFiles])
        let images = files
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !images.isEmpty else { throw StoryError.noImages(folder) }

        let storyText = try? String(contentsOf: folder.appendingPathComponent("story.txt"), encoding: .utf8)
        let paragraphs = storyText.map(splitParagraphs) ?? []

        let scenes = images.enumerated().map { index, url -> StoryScene in
            let textURL = url.deletingPathExtension().appendingPathExtension("txt")
            let text = (try? String(contentsOf: textURL, encoding: .utf8))
                ?? (index < paragraphs.count ? paragraphs[index] : "")
            return StoryScene(imageURL: url, text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return StoryProject(title: folder.lastPathComponent, folderURL: folder, scenes: scenes)
    }

    /// Writes the project back as `scenes.json`, so edits made in the app survive a reload.
    public static func saveManifest(_ project: StoryProject) throws {
        let folder = project.folderURL
        let manifest = Manifest(title: project.title, languages: project.languages.isEmpty ? nil : project.languages,
                                music: project.music.map { Manifest.Sound($0, in: folder) },
                                hero: project.look.hero.isBlank ? nil : project.look.hero,
                                style: project.look.style.isBlank ? nil : project.look.style,
                                scenes: project.scenes.map { scene in
            Manifest.Entry(
                image: relativePath(scene.imageURL, in: folder),
                text: scene.text,
                duration: scene.duration,
                transition: scene.transition,
                camera: scene.camera,
                framing: scene.framing.isEmpty ? nil : Dictionary(uniqueKeysWithValues: scene.framing.map {
                    ($0.key.rawValue, Manifest.Framing($0.value))
                }),
                prompt: scene.prompt.isEmpty ? nil : scene.prompt,
                picturePrompt: scene.picturePrompt.isEmpty ? nil : scene.picturePrompt,
                translations: scene.translations.isEmpty ? nil : scene.translations,
                endImage: scene.endImageURL.map { relativePath($0, in: folder) },
                clip: scene.clip.map { relativePath($0.url, in: folder) },
                clipDuration: scene.clip?.duration,
                useClip: scene.clip == nil ? nil : scene.useClip,
                variants: scene.variants.isEmpty ? nil : scene.variants.map { relativePath($0, in: folder) },
                placeholder: scene.isPlaceholder ? true : nil,
                live: scene.isLive ? true : nil,
                sounds: scene.sounds.isEmpty ? nil : scene.sounds.map { Manifest.Sound($0, in: folder) },
                stickers: scene.stickers.isEmpty ? nil : scene.stickers.map { Manifest.Sticker($0) }
            )
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        try data.write(to: folder.appendingPathComponent(manifestName), options: .atomic)
    }

    /// Path relative to the story folder when the file is inside it, absolute otherwise.
    static func relativePath(_ url: URL, in folder: URL) -> String {
        let base = folder.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return path }
        return String(path.dropFirst(base.count + 1))
    }

    static func resolve(_ path: String, in folder: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
    }

    static func splitParagraphs(_ text: String) -> [String] {
        var paragraphs: [String] = []
        var current: [String] = []
        for line in text.components(separatedBy: .newlines) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
                current = []
            } else {
                current.append(line.trimmingCharacters(in: .whitespaces))
            }
        }
        if !current.isEmpty { paragraphs.append(current.joined(separator: " ")) }
        return paragraphs
    }

    private static func loadManifest(at url: URL, folder: URL) throws -> StoryProject {
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
        } catch {
            throw StoryError.manifest(error.localizedDescription)
        }
        guard !manifest.scenes.isEmpty else { throw StoryError.noImages(folder) }

        let scenes = try manifest.scenes.map { entry -> StoryScene in
            let imageURL = resolve(entry.image, in: folder)
            guard FileManager.default.fileExists(atPath: imageURL.path) else {
                throw StoryError.unreadableImage(imageURL)
            }
            var scene = StoryScene(imageURL: imageURL, text: entry.text ?? "", duration: entry.duration,
                                   transition: entry.transition, camera: entry.camera)
            for (key, framing) in entry.framing ?? [:] {
                if let format = OutputFormat(rawValue: key), let value = framing.value { scene.framing[format] = value }
            }
            scene.prompt = entry.prompt ?? ""
            scene.picturePrompt = entry.picturePrompt ?? ""
            scene.translations = entry.translations ?? [:]
            scene.endImageURL = entry.endImage.map { resolve($0, in: folder) }
            if let clip = entry.clip, let duration = entry.clipDuration {
                let url = resolve(clip, in: folder)
                if FileManager.default.fileExists(atPath: url.path) {
                    scene.clip = SceneClip(url: url, duration: duration)
                }
            }
            scene.useClip = entry.useClip ?? true
            scene.variants = (entry.variants ?? []).map { resolve($0, in: folder) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            scene.isPlaceholder = entry.placeholder ?? false
            scene.isLive = entry.live ?? false
            scene.sounds = (entry.sounds ?? []).compactMap { $0.value(in: folder) }
            scene.stickers = (entry.stickers ?? []).compactMap(\.value)
            return scene
        }
        return StoryProject(title: manifest.title ?? folder.lastPathComponent, folderURL: folder, scenes: scenes,
                            languages: manifest.languages ?? [], music: manifest.music?.value(in: folder),
                            look: StoryLook(hero: manifest.hero ?? "", style: manifest.style ?? ""))
    }
}

private struct Manifest: Codable {
    struct Entry: Codable {
        var image: String
        var text: String?
        var duration: Double?
        var transition: TransitionStyle?
        var camera: CameraMove?
        /// Keyed by format: "16x9", "9x16".
        var framing: [String: Framing]?
        var prompt: String?
        var picturePrompt: String?
        var translations: [String: String]?
        var endImage: String?
        var clip: String?
        var clipDuration: Double?
        var useClip: Bool?
        var variants: [String]?
        var placeholder: Bool?
        var live: Bool?
        var sounds: [Sound]?
        var stickers: [Sticker]?
    }

    /// An emoji and its points: `t` is 0…1 of the scene, `x`/`y` 0…1 of the frame (origin bottom-left),
    /// `size` a fraction of the frame's shorter side, `rotation` degrees clockwise.
    struct Sticker: Codable {
        struct Key: Codable {
            var t: Double
            var x: Double
            var y: Double
            var size: Double
            var rotation: Double?
            var opacity: Double?
        }

        var emoji: String
        var curve: StickerCurve?
        var keys: [Key]

        init(_ sticker: SceneSticker) {
            emoji = sticker.emoji
            curve = sticker.curve == .smooth ? nil : sticker.curve
            keys = sticker.keys.map { key in
                Key(t: key.time, x: key.position.x, y: key.position.y, size: key.size,
                    rotation: key.rotation == 0 ? nil : key.rotation, opacity: key.opacity == 1 ? nil : key.opacity)
            }
        }

        var value: SceneSticker? {
            guard !emoji.isEmpty, !keys.isEmpty else { return nil }
            return SceneSticker(emoji: emoji, keys: keys.map { key in
                StickerKey(time: key.t, position: CGPoint(x: key.x, y: key.y), size: key.size,
                           rotation: key.rotation ?? 0, opacity: key.opacity ?? 1)
            }, curve: curve ?? .smooth)
        }
    }

    /// A sound file in the story folder with its volume and credit.
    struct Sound: Codable {
        var file: String
        var duration: Double
        var volume: Double
        var loops: Bool?
        var delay: Double?
        var credit: SoundCredit

        init(_ sound: SceneSound, in folder: URL) {
            file = StoryLoader.relativePath(sound.fileURL, in: folder)
            duration = sound.duration
            volume = sound.volume
            loops = sound.loops ? true : nil
            delay = sound.delay > 0 ? sound.delay : nil
            credit = sound.credit
        }

        /// nil when the file is gone (deleted by hand): the scene simply has no sound.
        func value(in folder: URL) -> SceneSound? {
            let url = StoryLoader.resolve(file, in: folder)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            return SceneSound(fileURL: url, duration: duration, volume: volume, loops: loops ?? false,
                              delay: delay ?? 0, credit: credit)
        }
    }

    /// Rectangles as [x, y, width, height], normalized, origin at bottom-left.
    struct Framing: Codable {
        var start: [Double]
        var end: [Double]

        init(_ framing: CameraFraming) {
            start = [framing.start.minX, framing.start.minY, framing.start.width, framing.start.height]
            end = [framing.end.minX, framing.end.minY, framing.end.width, framing.end.height]
        }

        var value: CameraFraming? {
            guard start.count == 4, end.count == 4 else { return nil }
            return CameraFraming(start: CGRect(x: start[0], y: start[1], width: start[2], height: start[3]),
                                 end: CGRect(x: end[0], y: end[1], width: end[2], height: end[3]))
        }
    }

    var title: String?
    var languages: [String]?
    var music: Sound?
    /// The story's hero and picture style (StoryLook).
    var hero: String?
    var style: String?
    var scenes: [Entry]
}
