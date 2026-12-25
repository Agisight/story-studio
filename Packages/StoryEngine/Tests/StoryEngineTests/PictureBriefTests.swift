import CoreGraphics
import Foundation
import XCTest
@testable import StoryEngine

final class PictureBriefTests: XCTestCase {
    private let frame = CGSize(width: 1920, height: 1080)

    private func brief(_ prompt: String, hero: String = "", style: String = "", scene: UUID = UUID(),
                       source: URL? = nil, strategy: PictureBrief.Strategy = .automatic) -> PictureBrief {
        PictureBrief(sceneID: scene, sceneNumber: 1, prompt: prompt, look: StoryLook(hero: hero, style: style),
                     title: "The Fox", source: source, strategy: strategy, frame: frame)
    }

    // MARK: What the window gets

    func testPromptHeroAndStyleGoInThatOrder() {
        let concepts = brief("the fox walks through snow", hero: "a small red fox", style: "watercolor").concepts
        XCTAssertEqual(concepts, [.text("the fox walks through snow"), .text("a small red fox"), .text("watercolor")])
    }

    func testAHeroThePromptAlreadyDescribesIsNotRepeated() {
        let concepts = brief("A small red fox sleeps", hero: "a small red fox").concepts
        XCTAssertEqual(concepts, [.text("A small red fox sleeps")])
    }

    func testALongDescriptionIsGivenToPickIdeasFrom() {
        let long = "the small red fox stands among tall snowy fir trees in a quiet winter forest, soft morning light"
        XCTAssertEqual(brief(long).concepts, [.extracted(long, title: "The Fox")])
    }

    func testEmptyPartsAreLeftOut() {
        XCTAssertEqual(brief("  ", hero: " ", style: "").concepts, [])
        XCTAssertEqual(brief("", style: "sketch").concepts, [.text("sketch")])
    }

    func testANewPictureNeverBuildsOnAnother() {
        XCTAssertEqual(brief("a fox", strategy: .edit).strategy, .new)
        XCTAssertEqual(brief("a fox", source: URL(fileURLWithPath: "/tmp/a.png"), strategy: .edit).strategy, .edit)
    }

    // MARK: One window after another

    func testPicturesOpenOneAfterAnother() {
        var queue = PictureQueue()
        let first = brief("one"), second = brief("two")
        queue.add([first, second])
        XCTAssertEqual(queue.current?.id, first.id)
        XCTAssertEqual(queue.position, 1)
        XCTAssertEqual(queue.total, 2)
        XCTAssertTrue(queue.contains(scene: second.sceneID))

        XCTAssertEqual(queue.finish()?.id, first.id)
        XCTAssertEqual(queue.current?.id, second.id)
        XCTAssertEqual(queue.position, 2)
        queue.finish()
        XCTAssertFalse(queue.isActive)
        XCTAssertEqual(queue.drawn, 2)
    }

    func testAClosedWindowWaitsForThePerson() {
        var queue = PictureQueue()
        let first = brief("one"), second = brief("two")
        queue.add([first, second])
        queue.cancelCurrent()
        XCTAssertTrue(queue.isPaused)
        XCTAssertNil(queue.current)
        XCTAssertTrue(queue.isActive)
        queue.resume()
        XCTAssertEqual(queue.current?.id, second.id)
        queue.cancelCurrent()
        // Nothing is left, so nothing waits.
        XCTAssertFalse(queue.isActive)
        XCTAssertFalse(queue.isPaused)
    }

    func testStopDropsTheRest() {
        var queue = PictureQueue()
        queue.add([brief("one"), brief("two"), brief("three")])
        queue.stop()
        XCTAssertFalse(queue.isActive)
    }

    func testANewerRequestForAWaitingSceneReplacesIt() {
        var queue = PictureQueue()
        let scene = UUID()
        queue.add([brief("first"), brief("old", scene: scene)])
        queue.add([brief("new", scene: scene)])
        XCTAssertEqual(queue.total, 2)
        queue.finish()
        XCTAssertEqual(queue.current?.prompt, "new")
    }

    func testADeletedSceneTakesItsPictureAlong() {
        var queue = PictureQueue()
        let first = brief("one"), second = brief("two")
        queue.add([first, second])
        queue.remove(scene: first.sceneID)
        XCTAssertEqual(queue.current?.id, second.id)
        XCTAssertEqual(queue.total, 1)
    }

    // MARK: Voice commands

    private func command(_ json: String) -> EditCommand? {
        EditPlan(JSONValue(json)!).commands.first
    }

    func testDrawCommands() {
        XCTAssertEqual(command(#"{"do":"draw","prompt":"a fox in a winter forest"}"#),
                       .draw(scene: nil, prompt: "a fox in a winter forest", keep: false))
        XCTAssertEqual(command(#"{"do":"draw","scene":2,"prompt":"the fox wears a hood","keep":true}"#),
                       .draw(scene: 2, prompt: "the fox wears a hood", keep: true))
        XCTAssertEqual(command(#"{"do":"edit_picture","prompt":"add a hood"}"#),
                       .draw(scene: nil, prompt: "add a hood", keep: true))
        XCTAssertNil(command(#"{"do":"draw"}"#))
    }

    func testDrawTheWholeStory() {
        let json = #"{"do":"draw_story","scenes":[{"scene":1,"prompt":"a fox wakes up"},{"scene":"3","prompt":"night"},{"scene":2}]}"#
        XCTAssertEqual(command(json), .drawStory(prompts: [1: "a fox wakes up", 3: "night"], onlyMissing: false))
        XCTAssertEqual(command(#"{"do":"draw_story","missing":true}"#), .drawStory(prompts: [:], onlyMissing: true))
        XCTAssertEqual(command(#"{"do":"draw","scene":"all","prompt":"x"}"#), .drawStory(prompts: [:], onlyMissing: false))
    }

    func testLookCommand() {
        XCTAssertEqual(command(#"{"do":"look","hero":"a red fox","art":"watercolor"}"#),
                       .look(hero: "a red fox", style: "watercolor"))
        XCTAssertEqual(command(#"{"do":"look","style":"pencil sketch"}"#), .look(hero: nil, style: "pencil sketch"))
        XCTAssertEqual(command(#"{"do":"set_hero","text":"a cat in glasses"}"#), .look(hero: "a cat in glasses", style: nil))
        XCTAssertNil(command(#"{"do":"look"}"#))
    }

    func testTheLookIsEditedAndUndone() throws {
        let project = StoryProject(title: "Test", folderURL: URL(fileURLWithPath: "/tmp/story"), scenes: [
            StoryScene(imageURL: URL(fileURLWithPath: "/tmp/a.png"), text: "A fox.", duration: 4),
        ], look: StoryLook(hero: "a fox", style: "sketch"))
        let settings = RenderSettings()
        let timeline = Timeline(project: project, settings: settings)
        let context = EditContext(project: project, timeline: timeline, time: 1, format: .landscape16x9,
                                  language: "en", names: EmojiNames())
        XCTAssertTrue(context.summary.contains("Hero of the pictures: “a fox”, style: “sketch”"), context.summary)

        var editor = StoryEditor(project: project, settings: settings,
                                 pictures: [.init(size: CGSize(width: 1600, height: 1000), focus: nil)], context: context)
        _ = try editor.apply(.look(hero: "a red fox in a hood", style: nil))
        XCTAssertEqual(editor.project.look, StoryLook(hero: "a red fox in a hood", style: "sketch"))

        let before = StoryEditStep.State(project: project, transition: .crossfade, shownLanguage: nil)
        let after = StoryEditStep.State(project: editor.project, transition: .crossfade, shownLanguage: nil)
        let step = StoryEditStep(title: "hero", before: before, after: after)
        XCTAssertFalse(step.isEmpty)
        var now = after
        step.undo(&now)
        XCTAssertEqual(now.project.look.hero, "a fox")
    }

    func testTheLookIsSavedWithTheStory() throws {
        let folder = try TestStory.makeFolder(texts: ["A fox.", "Snow."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        project.look = StoryLook(hero: "a small red fox", style: "watercolor")
        try StoryLoader.saveManifest(project)
        XCTAssertEqual(try StoryLoader.load(folder: folder).look, project.look)
    }
}
