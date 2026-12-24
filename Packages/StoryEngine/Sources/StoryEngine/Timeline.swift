import Foundation

public struct TimelineScene: Equatable, Sendable {
    public let start: Double
    public let duration: Double
    /// Transition into this scene and how long it overlaps the previous one (0 for the first scene or a cut).
    public let transition: TransitionStyle
    public let transitionDuration: Double
    public let camera: CameraMove

    public var end: Double { start + duration }
}

public struct SubtitleCue: Equatable, Sendable {
    public let sceneIndex: Int
    public let start: Double
    public let end: Double
    public let text: String
}

/// When every scene and subtitle starts and ends. Scenes overlap by the length of the transition between them.
public struct Timeline: Sendable {
    public let scenes: [TimelineScene]
    public let cues: [SubtitleCue]
    public let duration: Double

    public init(project: StoryProject, settings: RenderSettings) {
        let count = project.scenes.count
        let transitionIn: [Double] = project.scenes.indices.map { index in
            guard index > 0 else { return 0 }
            let style = project.scenes[index].transition ?? settings.transition
            return style == .cut ? 0 : max(settings.transitionDuration, 0)
        }

        var scenes: [TimelineScene] = []
        var cursor = 0.0
        for (index, scene) in project.scenes.enumerated() {
            let transitionOut = index + 1 < count ? transitionIn[index + 1] : 0
            let wanted = scene.duration
                ?? max(Self.autoDuration(for: scene.text, settings: settings), scene.activeClip?.duration ?? 0)
            // Keep at least a second of the scene fully on screen between transitions.
            let duration = max(wanted, transitionIn[index] + transitionOut + 1)
            let start = max(0, cursor - transitionIn[index])
            scenes.append(TimelineScene(
                start: start,
                duration: duration,
                transition: index == 0 ? .cut : (scene.transition ?? settings.transition),
                transitionDuration: transitionIn[index],
                camera: scene.camera ?? (index.isMultiple(of: 2) ? .pushIn : .pullOut)
            ))
            cursor = start + duration
        }

        self.scenes = scenes
        self.duration = cursor
        self.cues = Self.makeCues(project: project, scenes: scenes, settings: settings)
    }

    public static func autoDuration(for text: String, settings: RenderSettings) -> Double {
        let characters = Double(text.trimmingCharacters(in: .whitespacesAndNewlines).count)
        return max(settings.minSceneDuration, characters / max(settings.charactersPerSecond, 1) + 1)
    }

    /// The latest scene that has started by `time`. During a transition this is the incoming scene.
    public func sceneIndex(at time: Double) -> Int {
        var result = 0
        for (index, scene) in scenes.enumerated() where scene.start <= time {
            result = index
        }
        return result
    }

    public func cueIndex(at time: Double) -> Int? {
        cues.firstIndex { $0.start <= time && time < $0.end }
    }

    /// Subtitles switch in the middle of a transition; a scene's text is split into cues
    /// that share the scene's time in proportion to their length.
    private static func makeCues(project: StoryProject, scenes: [TimelineScene], settings: RenderSettings) -> [SubtitleCue] {
        var cues: [SubtitleCue] = []
        for (index, scene) in scenes.enumerated() {
            let chunks = SubtitleSplitter.chunks(from: project.scenes[index].text)
            guard !chunks.isEmpty else { continue }
            let isLast = index == scenes.count - 1
            let windowStart = index == 0 ? scene.start + 0.2 : scene.start + scene.transitionDuration / 2
            let windowEnd = isLast ? scene.end - 0.3 : scene.end - scenes[index + 1].transitionDuration / 2
            let window = max(windowEnd - windowStart, 0.5)

            let weights = chunks.map { Double(max($0.count, 10)) }
            let total = weights.reduce(0, +)
            var cursor = windowStart
            for (chunk, weight) in zip(chunks, weights) {
                let length = window * weight / total
                cues.append(SubtitleCue(sceneIndex: index, start: cursor, end: cursor + length, text: chunk))
                cursor += length
            }
        }
        return cues
    }
}
