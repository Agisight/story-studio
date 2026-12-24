import CoreImage
import XCTest
@testable import StoryEngine

final class FramingTests: XCTestCase {
    func testFittedRectKeepsOutputAspectInPixels() {
        let imageSize = CGSize(width: 4000, height: 3000)
        for format in OutputFormat.allCases {
            let rect = CameraPlanner.fittedRect(center: CGPoint(x: 0.95, y: 0.1), widthFraction: 0.4,
                                                imageSize: imageSize, aspect: format.aspect)
            let pixelAspect = rect.width * imageSize.width / (rect.height * imageSize.height)
            XCTAssertEqual(pixelAspect, format.aspect, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(rect.minX, 0)
            XCTAssertGreaterThanOrEqual(rect.minY, 0)
            XCTAssertLessThanOrEqual(rect.maxX, 1.0001)
            XCTAssertLessThanOrEqual(rect.maxY, 1.0001)
        }
    }

    func testFittedRectNeverExceedsImage() {
        let rect = CameraPlanner.fittedRect(center: CGPoint(x: 0.5, y: 0.5), widthFraction: 5,
                                            imageSize: CGSize(width: 1000, height: 1000), aspect: 16 / 9)
        XCTAssertEqual(rect.width, 1, accuracy: 0.0001)
        XCTAssertLessThanOrEqual(rect.height, 1)
    }

    func testManualFramingOverridesAutomatic() {
        let framing = CameraFraming(start: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
                                    end: CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5))
        let path = CameraPlanner.normalizedPath(imageSize: CGSize(width: 1000, height: 1000), aspect: 1,
                                                focus: nil, move: .pushIn, framing: framing)
        XCTAssertEqual(path.start, framing.start)
        XCTAssertEqual(path.end, framing.end)
    }

    func testManifestKeepsFramingPromptAndClip() throws {
        let folder = try TestStory.makeFolder(texts: ["One.", "Two."])
        defer { try? FileManager.default.removeItem(at: folder) }

        var project = try StoryLoader.load(folder: folder)
        let clipURL = folder.appendingPathComponent("Clips/scene-1.mp4")
        try FileManager.default.createDirectory(at: clipURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: clipURL)
        let framing = CameraFraming(start: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.4),
                                    end: CGRect(x: 0.2, y: 0.3, width: 0.3, height: 0.24))
        project.scenes[0].framing[.portrait9x16] = framing
        project.scenes[0].prompt = "The cat turns its head"
        project.scenes[0].endImageURL = project.scenes[1].imageURL
        project.scenes[0].clip = SceneClip(url: clipURL, duration: 4.04)
        project.scenes[0].useClip = false
        try StoryLoader.saveManifest(project)

        let manifest = try String(contentsOf: folder.appendingPathComponent("scenes.json"), encoding: .utf8)
        XCTAssertTrue(manifest.contains("\"clip\" : \"Clips/scene-1.mp4\""), manifest)

        let reloaded = try StoryLoader.load(folder: folder).scenes[0]
        XCTAssertEqual(reloaded.framing[.portrait9x16], framing)
        XCTAssertNil(reloaded.framing[.landscape16x9])
        XCTAssertEqual(reloaded.prompt, "The cat turns its head")
        XCTAssertEqual(reloaded.endImageURL?.lastPathComponent, "02.png")
        XCTAssertEqual(reloaded.clip?.duration, 4.04)
        XCTAssertEqual(reloaded.clip?.url.standardizedFileURL, clipURL.standardizedFileURL)
        XCTAssertFalse(reloaded.useClip)
    }

    func testClipLengthSetsDefaultSceneDuration() {
        var project = TestStory.project(texts: ["Hi"])
        project.scenes[0].clip = SceneClip(url: URL(fileURLWithPath: "/tmp/x.mp4"), duration: 9)
        XCTAssertEqual(Timeline(project: project, settings: RenderSettings()).duration, 9)
        project.scenes[0].useClip = false
        XCTAssertEqual(Timeline(project: project, settings: RenderSettings()).duration, RenderSettings().minSceneDuration)
    }
}

final class AnimatorTests: XCTestCase {
    func testLTXSizesAreMultiplesOf64() {
        let (w, h) = MLXVideoAnimator.size(aspect: 3 / 2, longSide: 768)
        XCTAssertEqual(w, 768)
        XCTAssertEqual(h, 512)
        let (pw, ph) = MLXVideoAnimator.size(aspect: 9 / 16, longSide: 768)
        XCTAssertEqual(ph, 768)
        XCTAssertEqual(pw % 64, 0)
    }

    func testCloudDurationsAndErrors() {
        XCTAssertEqual(GeminiVideoAnimator.duration(for: 3), 4)
        XCTAssertEqual(GeminiVideoAnimator.duration(for: 5.5), 6)
        XCTAssertEqual(GeminiVideoAnimator.duration(for: 12), 8)
        let noCredits = GrokVideoAnimator.explain(code: 403, body: #"{"error":"Your newly created teams doesn't have any credits yet."}"#)
        XCTAssertTrue(noCredits.contains("console.x.ai"))
        XCTAssertTrue(GeminiVideoAnimator.explain(code: 429, body: "quota").contains("billing"))
    }

    func testWanLauncherKeepsT5InBFloat16() {
        let code = WanVideoAnimator.lightT5Launcher
        XCTAssertTrue(code.contains("mx.bfloat16"))
        XCTAssertTrue(code.contains("generate.load_t5_encoder = load_t5_bf16"))
        XCTAssertTrue(code.hasPrefix("import inspect"))
        XCTAssertTrue(code.contains("del arguments[index:index + 2]"))
    }

    func testPlaygroundKeepsEnglishText() async {
        let english = await PlaygroundInput.english("A nine-tailed fox steps out of an ancient glowing gate")
        XCTAssertEqual(english, "A nine-tailed fox steps out of an ancient glowing gate")
        XCTAssertFalse(PlaygroundInput.understood.contains("ru"))
    }

    func testShortSceneTextBorrowsTheSlideHeadline() {
        let lines = ["Секретный свиток Академии", "Искусство промпт-инжиниринга", "Главная мысль"]
        XCTAssertEqual(PlaygroundInput.describe("Начало", slideLines: lines),
                       "Начало. Секретный свиток Академии Искусство промпт-инжиниринга Главная мысль")
        XCTAssertEqual(PlaygroundInput.describe("A fox walks out of a glowing gate at night", slideLines: lines),
                       "A fox walks out of a glowing gate at night")
    }

    func testLocalizedProjectSwapsTextAndFitsTheVoice() throws {
        let folder = try TestStory.makeFolder(texts: ["Начало истории.", "Конец."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        project.scenes[0].translations["de"] = "Der Anfang der Geschichte."
        let settings = RenderSettings()
        let localized = StoryLocalizer.project(project, in: "de", narration: [9, nil], settings: settings)
        XCTAssertEqual(localized.scenes[0].text, "Der Anfang der Geschichte.")
        XCTAssertEqual(localized.scenes[1].text, "Конец.")
        XCTAssertEqual(localized.scenes[0].duration ?? 0, 9 + settings.transitionDuration * 2 + 0.6, accuracy: 0.001)
        XCTAssertNil(localized.scenes[1].duration)
        XCTAssertEqual(StoryLocalizer.sourceLanguage(of: project), "ru")

        project.languages = ["de"]
        try StoryLoader.saveManifest(project)
        let reloaded = try StoryLoader.load(folder: folder)
        XCTAssertEqual(reloaded.languages, ["de"])
        XCTAssertEqual(reloaded.scenes[0].translations["de"], "Der Anfang der Geschichte.")
    }

    func testStoryScriptReadsTheModelAnswerAndMakesAProject() throws {
        let answer = """
            <think>short</think>
            ```json
            {"title": "Лиса", "scenes": [
              {"text": "Лиса вышла из ворот.", "picture": "A fox steps out of an old gate at dawn"},
              {"text": " ", "picture": "empty"},
              {"text": "И ушла в лес.", "picture": "The fox walks into a misty forest"}
            ]}
            ```
            """
        let script = try StoryScript.parse(answer)
        XCTAssertEqual(script.title, "Лиса")
        XCTAssertEqual(script.scenes.map(\.text), ["Лиса вышла из ворот.", "И ушла в лес."])
        XCTAssertThrowsError(try StoryScript.parse("Sorry, I can't."))

        let parent = FileManager.default.temporaryDirectory.appendingPathComponent("StoryScript-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: parent) }
        let folder = try script.makeProject(in: parent, story: "Лиса вышла из ворот и ушла в лес.")
        let project = try StoryLoader.load(folder: folder)
        XCTAssertEqual(project.title, "Лиса")
        XCTAssertEqual(project.scenes.count, 2)
        XCTAssertTrue(project.scenes[0].isPlaceholder)
        XCTAssertEqual(project.scenes[1].picturePrompt, "The fox walks into a misty forest")
    }

    func testWanTilingIsDroppedForTheBareScript() {
        let arguments = ["--steps", "15", "--tiling", "aggressive", "--output-path", "a.mp4"]
        XCTAssertEqual(WanVideoAnimator.withoutTiling(arguments), ["--steps", "15", "--output-path", "a.mp4"])
        XCTAssertEqual(WanVideoAnimator.withoutTiling(["--steps", "15"]), ["--steps", "15"])
    }

    func testWanFramesAreCappedForSmallMacs() {
        XCTAssertEqual(WanVideoAnimator.frameCount(duration: 4, maxFrames: 73), 73)
        XCTAssertEqual(WanVideoAnimator.frameCount(duration: 2, maxFrames: 73), 49)
        XCTAssertEqual(WanVideoAnimator.frameCount(duration: 10), 121)
    }

    func testWanReadyModelSkipsConversion() {
        let ready = WanModelInstaller(variant: .ti2v5B, python: URL(fileURLWithPath: "/"))
        XCTAssertEqual(ready.repo, "Anes1032/Wan2.2-TI2V-5B-mlx-q8")
        XCTAssertEqual(ready.steps, [.libraries, .download])
        let convert = WanModelInstaller(variant: .ti2v5B, useReady: false, python: URL(fileURLWithPath: "/"))
        XCTAssertEqual(convert.repo, "Wan-AI/Wan2.2-TI2V-5B")
        XCTAssertEqual(convert.steps.count, 4)
    }

    func testWanSizesAndFrames() {
        let (tw, th) = WanVideoAnimator.size(aspect: 16 / 9, longSide: 256)
        XCTAssertEqual(tw, 256)
        XCTAssertEqual(th, 160)
        let (w, h) = WanVideoAnimator.size(aspect: 16 / 9, longSide: 832)
        XCTAssertEqual(w, 832)
        XCTAssertEqual(h % 32, 0)
        XCTAssertEqual(WanVideoAnimator.frameCount(duration: 4) % 4, 1)
        XCTAssertLessThanOrEqual(WanVideoAnimator.frameCount(duration: 30), 121)
    }

    func testLTXFrameCountIsEightKPlusOne() {
        XCTAssertEqual(MLXVideoAnimator.frameCount(duration: 4, fps: 24), 97)
        XCTAssertEqual(MLXVideoAnimator.frameCount(duration: 0.1, fps: 24) % 8, 1)
    }

    func testInstallerFindsLTXCommand() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("MLXSetup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let installer = MLXVideoInstaller(folder: folder)
        XCTAssertNil(installer.installedExecutable)

        let bin = folder.appendingPathComponent(".venv/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["python", "mlx_video.ltx_2.generate"] {
            let url = bin.appendingPathComponent(name)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        XCTAssertEqual(installer.installedExecutable?.lastPathComponent, "mlx_video.ltx_2.generate")
    }

    func testProgressParsesTqdmAndPhases() {
        var progress = GenerationProgress()
        progress.consume("/venv/lib/python3.12/site-packages/x.py:12: UserWarning: something")
        progress.consume("warnings.warn(")
        XCTAssertEqual(progress.phase, .starting)

        progress.consume("Fetching 12 files:  25%|##5       | 3/12 [00:04<00:12,  1.30s/it]")
        XCTAssertEqual(progress.phase, .downloading)
        XCTAssertEqual(progress.fraction ?? 0, 0.25, accuracy: 0.001)
        XCTAssertEqual(progress.detail, "3/12")
        XCTAssertEqual(progress.remaining, 12)

        progress.consume("Loading model weights")
        XCTAssertEqual(progress.phase, .loading)
        XCTAssertNil(progress.fraction)

        progress.consume("Denoising:  40%|####      | 12/30 [01:20<1:02:05,  1.67s/it]")
        XCTAssertEqual(progress.phase, .generating)
        XCTAssertEqual(progress.fraction ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(progress.remaining, 3725)

        progress.consume("Decoding video with VAE")
        XCTAssertEqual(progress.phase, .decoding)
    }

    func testModelSizeCountsWeightsAndConfigs() throws {
        let json = """
        [{"type":"directory","path":"vae","size":0},
         {"type":"file","path":"model.safetensors","size":134,"lfs":{"size":40000000000}},
         {"type":"file","path":"vae/config.json","size":512},
         {"type":"file","path":"README.md","size":9000}]
        """
        let info = try ModelSizeProbe.total(fromJSON: Data(json.utf8))
        XCTAssertEqual(info.files, 2)
        XCTAssertEqual(info.bytes, 40_000_000_512)
    }

    func testLogTailReturnsLastProgressLine() {
        let tail = LogTail()
        XCTAssertEqual(tail.append("Loading\n 10%|#\r 20%|##\r"), "20%|##")
        XCTAssertTrue(tail.text.contains("Loading"))
    }
}

final class PictureTests: XCTestCase {
    func testPlaceholderSceneIsPreparedWithoutFocus() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Placeholder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("Generated/scene-03-placeholder.png")
        try PlaceholderImage.write(number: 3, text: "A fox crosses the frozen river at dawn.", to: url)

        var scene = StoryScene(imageURL: url, text: "A fox crosses the frozen river at dawn.")
        scene.isPlaceholder = true
        let prepared = try await StoryRenderer.prepareScene(scene)
        XCTAssertEqual(prepared.pixelSize, CGSize(width: 1920, height: 1080))
        XCTAssertNil(prepared.focus)
    }

    func testManifestKeepsVariantsAndPlaceholder() throws {
        let folder = try TestStory.makeFolder(texts: ["One."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        let variant = folder.appendingPathComponent("Generated/scene-01-1.png")
        try PlaceholderImage.write(number: 1, text: "One.", to: variant)
        project.scenes[0].variants = [project.scenes[0].imageURL, variant]
        project.scenes[0].imageURL = variant
        project.scenes[0].isPlaceholder = false
        project.scenes[0].picturePrompt = "A fox steps out of a glowing gate"
        try StoryLoader.saveManifest(project)

        let reloaded = try StoryLoader.load(folder: folder).scenes[0]
        XCTAssertEqual(reloaded.picturePrompt, "A fox steps out of a glowing gate")
        XCTAssertEqual(reloaded.imageURL.lastPathComponent, "scene-01-1.png")
        XCTAssertEqual(reloaded.variants.map(\.lastPathComponent), ["01.png", "scene-01-1.png"])
        XCTAssertFalse(reloaded.isPlaceholder)
    }

    func testLiveSceneIsSavedAndRenders() async throws {
        let folder = try TestStory.makeFolder(texts: ["One.", "Two."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        project.scenes[0].isLive = true
        try StoryLoader.saveManifest(project)
        XCTAssertTrue(try StoryLoader.load(folder: folder).scenes[0].isLive)
        XCTAssertFalse(try StoryLoader.load(folder: folder).scenes[1].isLive)

        // Vision may or may not find a subject in a synthetic picture; either way a frame must come out.
        let prepared = try await StoryRenderer.prepare(project, maxPixelSize: 640)
        let composer = FrameComposer(project: project, prepared: prepared, format: .landscape16x9, settings: RenderSettings())
        let image = composer.cgImage(at: 1.0, context: CIContext(), scale: 0.25)
        XCTAssertNotNil(image)
    }
}
