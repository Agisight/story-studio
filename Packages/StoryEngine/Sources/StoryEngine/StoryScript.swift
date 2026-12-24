import Foundation

/// A story split into scenes by a language model: what each scene says and what its picture shows.
public struct StoryScript: Codable, Equatable, Sendable {
    public struct Scene: Codable, Equatable, Sendable {
        /// Subtitle text, in the story's language.
        public var text: String
        /// What to draw, in English, for Image Playground or Stable Diffusion.
        public var picture: String

        public init(text: String, picture: String) {
            self.text = text
            self.picture = picture
        }
    }

    public var title: String
    public var scenes: [Scene]

    public init(title: String, scenes: [Scene]) {
        self.title = title
        self.scenes = scenes
    }

    /// The instructions the model gets. Scene text stays in the story's own language; picture
    /// descriptions are English because the picture generators read English best.
    public static let instructions = """
        You split a short story into scenes for an illustrated video with subtitles.
        Answer with JSON only, no other text, in exactly this shape:
        {"title": "...", "scenes": [{"text": "...", "picture": "..."}]}
        Rules:
        - 3 to 12 scenes, in story order, covering the whole story.
        - "text": one or two sentences of the story for the subtitle, in the story's own language, close to the original words.
        - "picture": in English, one sentence describing a single illustration for the scene: who is in it, where, what they do, the mood. No text or letters in the picture.
        - "title": a short title in the story's language.
        """

    /// Reads the model's answer: the JSON object in it, even with a thinking block or a code fence around it.
    public static func parse(_ output: String) throws -> StoryScript {
        var text = output
        if let end = text.range(of: "</think>") { text = String(text[end.upperBound...]) }
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close else {
            throw StoryError.manifest("the model didn't answer with scenes")
        }
        let json = Data(text[open...close].utf8)
        do {
            var script = try JSONDecoder().decode(StoryScript.self, from: json)
            script.scenes = script.scenes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !script.scenes.isEmpty else { throw StoryError.manifest("the model returned no scenes") }
            return script
        } catch let error as StoryError {
            throw error
        } catch {
            throw StoryError.manifest("the model's scenes couldn't be read (\(error.localizedDescription))")
        }
    }

    /// Writes a new story folder: a stand-in picture per scene, its text, its picture description and the
    /// original story. Draw All then draws every picture from its description.
    public func makeProject(in parent: URL, story: String) throws -> URL {
        let fm = FileManager.default
        var name = StoryRenderer.fileSafe(title)
        var folder = parent.appendingPathComponent(name, isDirectory: true)
        var number = 2
        while fm.fileExists(atPath: folder.path) {
            name = "\(StoryRenderer.fileSafe(title)) \(number)"
            folder = parent.appendingPathComponent(name, isDirectory: true)
            number += 1
        }
        let generated = folder.appendingPathComponent("Generated", isDirectory: true)
        try fm.createDirectory(at: generated, withIntermediateDirectories: true)
        try story.write(to: folder.appendingPathComponent("story-source.txt"), atomically: true, encoding: .utf8)

        let scenes = try self.scenes.enumerated().map { index, entry -> StoryScene in
            let url = generated.appendingPathComponent(String(format: "placeholder-%02d.png", index + 1))
            try PlaceholderImage.write(number: index + 1, text: entry.text, to: url)
            var scene = StoryScene(imageURL: url, text: entry.text)
            scene.picturePrompt = entry.picture
            scene.isPlaceholder = true
            return scene
        }
        try StoryLoader.saveManifest(StoryProject(title: title, folderURL: folder, scenes: scenes))
        return folder
    }
}
