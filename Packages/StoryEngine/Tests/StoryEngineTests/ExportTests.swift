import AVFoundation
import CoreImage
import XCTest
@testable import StoryEngine

/// End-to-end: folder of pictures and texts → two MP4 files with the right size and length.
final class ExportTests: XCTestCase {
    func testLoaderPairsImagesWithTexts() throws {
        let folder = try TestStory.makeFolder(texts: ["First.", "Second."])
        defer { try? FileManager.default.removeItem(at: folder) }

        let project = try StoryLoader.load(folder: folder)
        XCTAssertEqual(project.scenes.map(\.text), ["First.", "Second."])
        XCTAssertEqual(project.scenes.map(\.imageURL.lastPathComponent), ["01.png", "02.png"])

        try StoryLoader.saveManifest(project)
        let reloaded = try StoryLoader.load(folder: folder)
        XCTAssertEqual(reloaded.scenes.map(\.text), ["First.", "Second."])
    }

    func testStoryTextIsSplitByParagraphs() {
        XCTAssertEqual(StoryLoader.splitParagraphs("One\nline two\n\n\nThree\n"), ["One line two", "Three"])
    }

    func testExportsBothFormats() async throws {
        let folder = try TestStory.makeFolder(texts: [
            "Жил-был кот. Он любил смотреть на звёзды.",
            "One night a star fell into the garden.",
        ])
        defer { try? FileManager.default.removeItem(at: folder) }

        let project = try StoryLoader.load(folder: folder)
        var settings = RenderSettings()
        settings.fps = 10
        let prepared = try await StoryRenderer.prepare(project)
        XCTAssertEqual(prepared.count, 2)
        if let focus = prepared[0].focus {
            // The bright circle is at (0.25, 0.6); saliency may be unavailable on some CI machines.
            XCTAssertTrue(focus.insetBy(dx: -0.05, dy: -0.05).contains(CGPoint(x: 0.25, y: 0.6)), "\(focus)")
        }

        let results = try await StoryRenderer.export(project: project, prepared: prepared,
                                                     formats: OutputFormat.allCases,
                                                     outputFolder: folder.appendingPathComponent("Export"),
                                                     settings: settings)
        XCTAssertEqual(results.count, 2)

        let expected = Timeline(project: project, settings: settings).duration
        for result in results {
            let asset = AVURLAsset(url: result.videoURL)
            let duration = try await asset.load(.duration).seconds
            XCTAssertEqual(duration, expected, accuracy: 0.25)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let size = try await track.load(.naturalSize)
            XCTAssertEqual(size, result.format.size)
            let srt = try XCTUnwrap(result.subtitlesURL)
            XCTAssertTrue(try String(contentsOf: srt, encoding: .utf8).contains("Жил-был кот"))
        }
    }

    /// A rendered video stands in for a generated clip: the scene should take the clip's length and export.
    func testExportUsesGeneratedClip() async throws {
        let folder = try TestStory.makeFolder(texts: ["Clip source one.", "Clip source two."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var settings = RenderSettings()
        settings.fps = 10

        let source = try StoryLoader.load(folder: folder)
        let sourcePrepared = try await StoryRenderer.prepare(source)
        let clipURL = try await StoryRenderer.export(project: source, prepared: sourcePrepared,
                                                     formats: [.landscape16x9],
                                                     outputFolder: folder.appendingPathComponent("Clips"),
                                                     settings: settings)[0].videoURL
        let clip = try await PreparedClip.load(clipURL)
        XCTAssertGreaterThan(clip.duration, RenderSettings().minSceneDuration)

        var project = source
        project.scenes = [source.scenes[0]]
        project.scenes[0].text = "Hi"
        project.scenes[0].clip = SceneClip(url: clipURL, duration: clip.duration)
        var prepared = [sourcePrepared[0]]
        prepared[0].clip = clip

        let composer = FrameComposer(project: project, prepared: prepared, format: .portrait9x16, settings: settings)
        XCTAssertEqual(composer.timeline.duration, clip.duration, accuracy: 0.01)
        // Scrub backwards to exercise reopening the reader.
        let context = CIContext()
        XCTAssertNotNil(composer.cgImage(at: 5, context: context))
        XCTAssertNotNil(composer.cgImage(at: 1, context: context))

        let results = try await StoryRenderer.export(project: project, prepared: prepared, formats: [.portrait9x16],
                                                     outputFolder: folder.appendingPathComponent("Export"),
                                                     settings: settings)
        let duration = try await AVURLAsset(url: results[0].videoURL).load(.duration).seconds
        XCTAssertEqual(duration, clip.duration, accuracy: 0.25)
    }

    func testPreviewFrameHasOutputSize() throws {
        let folder = try TestStory.makeFolder(texts: ["Hello."])
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = try StoryLoader.load(folder: folder)
        let prepared = [PreparedScene(image: try ImageLoader.load(project.scenes[0].imageURL, maxPixelSize: 4096),
                                      thumbnail: try ImageLoader.load(project.scenes[0].imageURL, maxPixelSize: 200),
                                      focus: CGRect(x: 0.2, y: 0.5, width: 0.1, height: 0.2))]
        let composer = FrameComposer(project: project, prepared: prepared, format: .portrait9x16,
                                     settings: RenderSettings())
        let image = try XCTUnwrap(composer.cgImage(at: 1, context: CIContext()))
        XCTAssertEqual(image.width, 1080)
        XCTAssertEqual(image.height, 1920)
    }
}
