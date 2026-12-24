import Foundation

public struct ExportResult: Identifiable, Sendable {
    public let format: OutputFormat
    /// nil for the story's own language.
    public var language: String? = nil
    public let videoURL: URL
    public let subtitlesURL: URL?
    /// `<title>_credits.txt`: authors and licences of the sounds, when the story has any.
    public var creditsURL: URL? = nil

    public var id: URL { videoURL }
}

/// The whole pipeline in two calls: `prepare` (decode + Vision) and `export` (one MP4 per format).
public enum StoryRenderer {
    public static func prepare(_ project: StoryProject, maxPixelSize: Int = 4096) async throws -> [PreparedScene] {
        var prepared: [PreparedScene] = []
        for scene in project.scenes {
            try Task.checkCancellation()
            prepared.append(try await prepareScene(scene, maxPixelSize: maxPixelSize))
        }
        return prepared
    }

    /// One scene: decode the picture, find the subject, open the clip. Used again when a picture changes.
    public static func prepareScene(_ scene: StoryScene, maxPixelSize: Int = 4096) async throws -> PreparedScene {
        // Decoding and Vision take hundreds of milliseconds per picture: always off the main thread,
        // whatever actor the caller is on. Default QoS (.medium) matches ImageIO's own worker threads,
        // so a faster thread never waits on a slower one (Xcode's priority-inversion warning).
        let still = try await Task.detached(priority: .medium) { () throws -> PreparedScene in
            let image = try ImageLoader.load(scene.imageURL, maxPixelSize: maxPixelSize)
            let thumbnail = (try? ImageLoader.load(scene.imageURL, maxPixelSize: 480)) ?? image
            // A placeholder has no subject; Vision would only find the caption.
            let focus = scene.isPlaceholder ? nil : SaliencyAnalyzer.focusRect(in: image)
            let subject = scene.isLive && !scene.isPlaceholder ? SubjectMasker.subject(in: image) : nil
            return PreparedScene(image: image, thumbnail: thumbnail, focus: focus, subject: subject)
        }.value
        var prepared = still
        if let sceneClip = scene.clip {
            prepared.clip = try? await PreparedClip.load(sceneClip.url)
        }
        return prepared
    }

    /// Writes `<title>_16x9.mp4`, `<title>_9x16.mp4` (and `.srt` next to them) into `outputFolder`, and
    /// `<title>_16x9_de.mp4`… for every other language in `languages` (nil is the story's own language).
    /// With `settings.narration` each scene is read aloud and lasts as long as its voice. Scene sounds and
    /// the story music are mixed in, and their authors and licences go to `<title>_credits.txt`.
    /// `progress` goes from 0 to 1 over all languages and formats.
    public static func export(project: StoryProject, prepared: [PreparedScene], formats: [OutputFormat],
                              outputFolder: URL, settings: RenderSettings, languages: [String?] = [nil],
                              progress: (@Sendable (Double) -> Void)? = nil) async throws -> [ExportResult] {
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        let exporter = VideoExporter()
        let baseName = fileSafe(project.title)
        let source = StoryLocalizer.sourceLanguage(of: project)
        let total = Double(formats.count * languages.count)
        var results: [ExportResult] = []
        let hasSounds = project.music != nil || project.scenes.contains { !$0.sounds.isEmpty }

        var creditsURL: URL?
        if let credits = SoundCredits.text(for: project) {
            let url = outputFolder.appendingPathComponent("\(baseName)_credits.txt")
            try credits.write(to: url, atomically: true, encoding: .utf8)
            creditsURL = url
        }

        for (languageStep, language) in languages.enumerated() {
            let spoken = language ?? source
            let suffix = language.map { "_\($0)" } ?? ""

            var narration: [URL?] = []
            var lengths: [Double?] = []
            if settings.narration {
                let folder = outputFolder.appendingPathComponent("Narration/\(spoken)", isDirectory: true)
                let texts = StoryLocalizer.project(project, in: language, settings: settings).scenes.map(\.text)
                for (index, text) in texts.enumerated() {
                    try Task.checkCancellation()
                    let url = folder.appendingPathComponent(String(format: "scene-%02d.m4a", index + 1))
                    let seconds = try await Narrator.record(text, language: spoken, to: url)
                    narration.append(seconds > 0 ? url : nil)
                    lengths.append(seconds > 0 ? seconds : nil)
                }
            }
            let localized = StoryLocalizer.project(project, in: language, narration: lengths, settings: settings)

            // One soundtrack per language (the scene lengths follow its narration), shared by all formats.
            var soundtrack: URL?
            if settings.narration || hasSounds {
                let timeline = Timeline(project: localized, settings: settings)
                let starts = StoryLocalizer.narrationStarts(timeline)
                let clips = zip(narration, starts).compactMap { url, start in url.map { (url: $0, start: start) } }
                let url = outputFolder.appendingPathComponent(".soundtrack-\(UUID().uuidString).m4a")
                if try await SoundtrackMixer.render(project: localized, timeline: timeline, narration: clips, to: url) {
                    soundtrack = url
                }
            }
            defer { if let soundtrack { try? FileManager.default.removeItem(at: soundtrack) } }

            for (formatStep, format) in formats.enumerated() {
                let step = Double(languageStep * formats.count + formatStep)
                let composer = FrameComposer(project: localized, prepared: prepared, format: format, settings: settings)
                let videoURL = outputFolder.appendingPathComponent("\(baseName)_\(format.rawValue)\(suffix).mp4")
                let silentURL = soundtrack != nil
                    ? outputFolder.appendingPathComponent(".silent-\(UUID().uuidString).mp4") : videoURL
                try await exporter.export(composer, fps: settings.fps, bitRate: settings.bitRate, to: silentURL) { value in
                    progress?((step + value) / total)
                }
                if let soundtrack {
                    defer { try? FileManager.default.removeItem(at: silentURL) }
                    try await NarrationMixer.mix(video: silentURL, clips: [(url: soundtrack, start: 0)], to: videoURL)
                }

                var subtitlesURL: URL?
                if settings.writeSRT, !composer.timeline.cues.isEmpty {
                    let url = videoURL.deletingPathExtension().appendingPathExtension("srt")
                    try SRTWriter.string(for: composer.timeline.cues).write(to: url, atomically: true, encoding: .utf8)
                    subtitlesURL = url
                }
                results.append(ExportResult(format: format, language: language, videoURL: videoURL,
                                            subtitlesURL: subtitlesURL, creditsURL: creditsURL))
            }
        }
        return results
    }

    static func fileSafe(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = name.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Story" : cleaned
    }
}

