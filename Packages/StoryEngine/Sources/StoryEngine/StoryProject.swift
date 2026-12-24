import CoreGraphics
import Foundation

/// How the camera moves relative to the main subject of a scene.
public enum CameraMove: String, Codable, CaseIterable, Sendable {
    case pushIn = "in"
    case pullOut = "out"

    public var title: String {
        switch self {
        case .pushIn: "Push in"
        case .pullOut: "Pull out"
        }
    }
}

/// Transition into a scene from the previous one.
public enum TransitionStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case crossfade
    case fadeBlack = "fade-black"
    case push
    case cut

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .crossfade: "Crossfade"
        case .fadeBlack: "Fade through black"
        case .push: "Push"
        case .cut: "Cut"
        }
    }
}

/// Hand-picked camera framing for one output format: crop rectangles at the start and end of the scene,
/// normalized to the image (0...1), origin at bottom-left. Their aspect matches the output format.
public struct CameraFraming: Codable, Equatable, Sendable {
    public var start: CGRect
    public var end: CGRect

    public init(start: CGRect, end: CGRect) {
        self.start = start
        self.end = end
    }
}

/// A short video generated from the scene picture (image-to-video).
public struct SceneClip: Equatable, Sendable {
    public var url: URL
    public var duration: Double

    public init(url: URL, duration: Double) {
        self.url = url
        self.duration = duration
    }
}

public struct StoryScene: Identifiable, Sendable {
    public var id = UUID()
    public var imageURL: URL
    public var text: String
    /// Seconds on screen; `nil` means "derive from text length" (or from the clip, if one is used).
    public var duration: Double?
    /// Transition into this scene; `nil` means the project default.
    public var transition: TransitionStyle?
    public var camera: CameraMove?
    /// Per-format framing chosen in the editor; formats without one use the automatic Vision framing.
    public var framing: [OutputFormat: CameraFraming] = [:]
    /// What should happen in the animated version of the picture.
    public var prompt = ""
    /// What a newly drawn picture should show; empty draws from the scene text.
    public var picturePrompt = ""
    /// The scene text in other languages, keyed by language code ("de", "ja", "zh-Hans").
    public var translations: [String: String] = [:]
    /// Last frame for the animation; `nil` lets the model decide.
    public var endImageURL: URL?
    public var clip: SceneClip?
    /// Use the generated clip instead of the still picture.
    public var useClip = true

    /// Generated pictures for this scene; `imageURL` is one of them once picked.
    public var variants: [URL] = []
    /// The picture is a stand-in drawn by the app for a scene that has only text.
    public var isPlaceholder = false
    /// "Living picture": the main subject is cut out with Vision and gently moves in front of
    /// the background (parallax, breathing, a light glint). No AI model, no download.
    public var isLive = false
    /// Sound effects or music under this scene (Freesound, Openverse).
    public var sounds: [SceneSound] = []
    /// Emoji over the scene, each animated by its own points.
    public var stickers: [SceneSticker] = []

    public var activeClip: SceneClip? { useClip ? clip : nil }

    public init(imageURL: URL, text: String, duration: Double? = nil,
                transition: TransitionStyle? = nil, camera: CameraMove? = nil) {
        self.imageURL = imageURL
        self.text = text
        self.duration = duration
        self.transition = transition
        self.camera = camera
    }
}

public struct StoryProject: Sendable {
    public var title: String
    public var folderURL: URL
    public var scenes: [StoryScene]
    /// Languages the story is also exported in, besides its own (codes such as "de", "ja").
    public var languages: [String] = []
    /// Music under the whole story: it loops and gets quieter while the narrator speaks.
    public var music: SceneSound?
    /// The hero and style every new picture of the story is drawn with.
    public var look = StoryLook()

    public init(title: String, folderURL: URL, scenes: [StoryScene], languages: [String] = [],
                music: SceneSound? = nil, look: StoryLook = StoryLook()) {
        self.title = title
        self.folderURL = folderURL
        self.scenes = scenes
        self.languages = languages
        self.music = music
        self.look = look
    }
}

public struct RenderSettings: Equatable, Sendable {
    public var fps: Int = 30
    public var transition: TransitionStyle = .crossfade
    public var transitionDuration: Double = 0.8
    public var minSceneDuration: Double = 3.5
    /// Reading speed used to size scenes and subtitle cues.
    public var charactersPerSecond: Double = 15
    public var burnInSubtitles = true
    public var writeSRT = true
    /// Each scene's text is read aloud by a system voice, and scenes last as long as the voice needs.
    public var narration = false
    public var bitRate = 12_000_000

    public init() {}
}

public enum StoryError: LocalizedError {
    case folderNotFound(URL)
    case noImages(URL)
    case unreadableImage(URL)
    case manifest(String)
    case export(String)

    public var errorDescription: String? {
        switch self {
        case .folderNotFound(let url): "Folder not found: \(url.path)"
        case .noImages(let url): "No images found in \(url.lastPathComponent). Add JPG, PNG or HEIC files."
        case .unreadableImage(let url): "Can't read image \(url.lastPathComponent)."
        case .manifest(let message): "scenes.json is invalid: \(message)"
        case .export(let message): "Export failed: \(message)"
        }
    }
}
