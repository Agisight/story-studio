import CoreGraphics
import Foundation
import XCTest
@testable import StoryEngine

final class StoryEditorTests: XCTestCase {
    private let imageSize = CGSize(width: 1600, height: 1000)

    private func story(_ texts: [String] = ["A fox.", "A river.", "Night."]) -> StoryProject {
        StoryProject(title: "Test", folderURL: URL(fileURLWithPath: "/tmp/story"), scenes: texts.map {
            StoryScene(imageURL: URL(fileURLWithPath: "/tmp/a.png"), text: $0, duration: 4)
        })
    }

    /// An editor for a request made with `scene` (from 0) on screen.
    private func editor(_ project: StoryProject, scene: Int = 0, shownLanguage: String? = nil,
                        select: ((StoryProject) -> EditSelection)? = nil) -> StoryEditor {
        let settings = RenderSettings()
        let timeline = Timeline(project: project, settings: settings)
        var names = EmojiNames()
        names.update(for: project)
        let context = EditContext(project: project, timeline: timeline, time: timeline.scenes[scene].start + 2,
                                  format: .landscape16x9, language: "en", shownLanguage: shownLanguage,
                                  selection: select?(project), names: names)
        return StoryEditor(project: project, settings: settings,
                           pictures: project.scenes.map { _ in .init(size: imageSize, focus: nil) }, context: context)
    }

    /// `CGRect.contains` compares exactly, and these edges are computed.
    private func isInside(_ inner: CGRect, _ outer: CGRect) -> Bool {
        inner.minX >= outer.minX - 1e-6 && inner.maxX <= outer.maxX + 1e-6
            && inner.minY >= outer.minY - 1e-6 && inner.maxY <= outer.maxY + 1e-6
    }

    // MARK: Text, length, transitions

    func testTextChangesTheLanguageOnScreen() throws {
        var project = story()
        project.languages = ["ru"]
        project.scenes[1].translations["ru"] = "Река."
        var editor = editor(project, scene: 1, shownLanguage: "ru")
        _ = try editor.apply(.text(scene: nil, text: "Широкая река.", language: nil))
        XCTAssertEqual(editor.project.scenes[1].translations["ru"], "Широкая река.")
        XCTAssertEqual(editor.project.scenes[1].text, "A river.")

        _ = try editor.apply(.text(scene: 1, text: "A red fox.", language: "en"))
        XCTAssertEqual(editor.project.scenes[0].text, "A red fox.")
    }

    func testATextTheAgentSawOnlyInPartIsNotRewritten() throws {
        let long = String(repeating: "word ", count: 100)
        var elsewhere = editor(story(["A fox.", long]))
        XCTAssertFalse(elsewhere.context.summary.contains(long))
        XCTAssertThrowsError(try elsewhere.apply(.text(scene: 2, text: "Short.", language: nil))) {
            XCTAssertEqual($0 as? EditError, .textTooLong(2))
        }
        var onScreen = editor(story(["A fox.", long]), scene: 1)
        XCTAssertTrue(onScreen.context.summary.contains(long))
        _ = try onScreen.apply(.text(scene: 2, text: "Short.", language: nil))
        XCTAssertEqual(onScreen.project.scenes[1].text, "Short.")
    }

    func testSceneNumbersMeanTheScenesTheUserSaw() throws {
        let project = story()
        var editor = editor(project)
        editor.project.scenes.remove(at: 0)
        _ = try editor.apply(.length(scene: 3, seconds: 7))
        XCTAssertEqual(editor.project.scenes[1].duration, 7)
        XCTAssertThrowsError(try editor.apply(.length(scene: 1, seconds: 7))) { XCTAssertEqual($0 as? EditError, .sceneGone) }
        XCTAssertThrowsError(try editor.apply(.length(scene: 9, seconds: 7))) { XCTAssertEqual($0 as? EditError, .noScene(9)) }
    }

    func testLengthIsLimitedAndCanGoBackToAutomatic() throws {
        var editor = editor(story())
        _ = try editor.apply(.length(scene: 1, seconds: 500))
        XCTAssertEqual(editor.project.scenes[0].duration, 60)
        _ = try editor.apply(.length(scene: 1, seconds: nil))
        XCTAssertNil(editor.project.scenes[0].duration)
    }

    func testTransitionForTheWholeStoryReplacesTheOwnOnes() throws {
        var project = story()
        project.scenes[2].transition = .cut
        var editor = editor(project)
        _ = try editor.apply(.transition(.story, .push))
        XCTAssertEqual(editor.settings.transition, .push)
        XCTAssertNil(editor.project.scenes[2].transition)
        XCTAssertThrowsError(try editor.apply(.transition(.scene(1), .push)))
    }

    // MARK: Camera

    func testCameraEndsOnTheSelectedObject() throws {
        let area = CGRect(x: 0.6, y: 0.1, width: 0.2, height: 0.3)
        var editor = editor(story()) {
            EditSelection(sceneID: $0.scenes[0].id, frame: CGRect(x: 0.7, y: 0.2, width: 0, height: 0), area: area)
        }
        let change = try editor.apply(.camera(scene: nil, .toSelection))
        XCTAssertEqual(change?.show, .sceneEnd(0))
        for format in OutputFormat.allCases {
            let framing = try XCTUnwrap(editor.project.scenes[0].framing[format])
            XCTAssertTrue(isInside(area, framing.end), "\(format): \(framing.end)")
            XCTAssertTrue(isInside(framing.end, CGRect(x: 0, y: 0, width: 1, height: 1)), "\(format): \(framing.end)")
            XCTAssertLessThan(framing.end.width, framing.start.width)
            for rect in [framing.start, framing.end] {
                XCTAssertEqual(rect.width * imageSize.width / (rect.height * imageSize.height), format.aspect, accuracy: 1e-6)
            }
        }
    }

    func testCameraNeedsSomethingPointedAt() {
        var editor = editor(story())
        XCTAssertThrowsError(try editor.apply(.camera(scene: nil, .toSelection))) {
            XCTAssertEqual($0 as? EditError, .nothingPointedAt)
        }
    }

    func testZoomTightensTheCloseEnd() throws {
        // Scene 2 pulls out by default, so its close end is the start.
        var editor = editor(story(), scene: 1)
        let before = CameraPlanner.automaticFraming(imageSize: imageSize, format: .landscape16x9, focus: nil, move: .pullOut)
        let change = try editor.apply(.camera(scene: nil, .zoom(1.5)))
        let after = try XCTUnwrap(editor.project.scenes[1].framing[.landscape16x9])
        XCTAssertEqual(after.start.width, before.start.width / 1.5, accuracy: 1e-6)
        XCTAssertEqual(after.end, before.end)
        XCTAssertEqual(change?.show, .sceneStart(1))
    }

    func testAutomaticCameraForgetsTheFraming() throws {
        var editor = editor(story())
        _ = try editor.apply(.camera(scene: 1, .zoom(2)))
        _ = try editor.apply(.camera(scene: 1, .pullOut))
        XCTAssertTrue(editor.project.scenes[0].framing.isEmpty)
        XCTAssertEqual(editor.project.scenes[0].camera, .pullOut)
        _ = try editor.apply(.camera(scene: 1, .automatic))
        XCTAssertNil(editor.project.scenes[0].camera)
    }

    // MARK: Emoji

    func testEmojiLandsWhereTheUserPointed() throws {
        var editor = editor(story()) {
            EditSelection(sceneID: $0.scenes[0].id, frame: CGRect(x: 0.2, y: 0.4, width: 0.2, height: 0.2))
        }
        let change = try editor.apply(.addEmoji(scene: nil, EmojiEdit(emoji: "🦊", size: 0.4)))
        let sticker = try XCTUnwrap(editor.project.scenes[0].stickers.first)
        XCTAssertEqual(change?.selectedEmoji, sticker.id)
        XCTAssertEqual(sticker.keys[0].position.x, 0.3, accuracy: 1e-9)
        XCTAssertEqual(sticker.keys[0].position.y, 0.5, accuracy: 1e-9)
        XCTAssertEqual(sticker.keys[0].size, 0.4, accuracy: 1e-9)
    }

    func testBiggerKeepsTheAnimation() throws {
        var project = story()
        project.scenes[0].stickers = [SceneSticker(emoji: "🎈", keys: [
            StickerKey(time: 0, position: CGPoint(x: 0.2, y: 0.5), size: 0.2),
            StickerKey(time: 1, position: CGPoint(x: 0.8, y: 0.5), size: 0.2),
        ])]
        var editor = editor(project)
        _ = try editor.apply(.changeEmoji(id: "e1", EmojiEdit(dy: 0.1, scale: 2)))
        let keys = editor.project.scenes[0].stickers[0].keys
        XCTAssertEqual(keys.map(\.size), [0.4, 0.4])
        XCTAssertEqual(keys.map { Double($0.position.x) }, [0.2, 0.8])
        XCTAssertEqual(Double(keys[1].position.y), 0.6, accuracy: 1e-9)
    }

    func testANewMotionNeverHidesTheEmoji() throws {
        for first in StickerPreset.allCases {
            for second in StickerPreset.allCases {
                var sticker = SceneSticker(emoji: "⭐️", keys: [StickerKey(position: CGPoint(x: 0.4, y: 0.5), size: 0.2)])
                first.apply(to: &sticker)
                second.apply(to: &sticker)
                let middle = sticker.value(at: 0.5)
                XCTAssertEqual(middle.size, 0.2, accuracy: 0.001, "\(first) → \(second)")
                XCTAssertEqual(middle.opacity, 1, accuracy: 0.001, "\(first) → \(second)")
                XCTAssertTrue((0...1).contains(middle.position.x), "\(first) → \(second)")
            }
        }
    }

    func testTheOnlyEmojiOnScreenNeedsNoName() throws {
        var project = story()
        project.scenes[0].stickers = [SceneSticker(emoji: "🎈")]
        var one = editor(project)
        _ = try one.apply(.removeEmoji(id: nil))
        XCTAssertTrue(one.project.scenes[0].stickers.isEmpty)

        project.scenes[0].stickers.append(SceneSticker(emoji: "🌙"))
        var two = editor(project)
        XCTAssertThrowsError(try two.apply(.removeEmoji(id: nil))) { XCTAssertEqual($0 as? EditError, .noEmoji) }
        _ = try two.apply(.removeEmoji(id: "e2"))
        XCTAssertEqual(two.project.scenes[0].stickers.map(\.emoji), ["🎈"])
    }

    // MARK: What the agent sees

    func testTheAgentSeesTheSelectionAndShortNames() {
        var project = story()
        project.scenes[1].stickers = [SceneSticker(emoji: "🎈")]
        let context = editor(project, scene: 1) {
            EditSelection(sceneID: $0.scenes[1].id, frame: CGRect(x: 0.25, y: 0.75, width: 0, height: 0), labels: ["fox"])
        }.context
        XCTAssertTrue(context.summary.contains("On screen: scene 2"), context.summary)
        XCTAssertTrue(context.summary.contains("x 0.25, y 0.75, looks like: fox"), context.summary)
        XCTAssertTrue(context.summary.contains("e1 🎈"), context.summary)
    }

    func testASelectionInAnotherSceneIsNotThis() {
        let context = editor(story(), scene: 2) { EditSelection(sceneID: $0.scenes[0].id, frame: .zero) }.context
        XCTAssertNil(context.currentSelection)
        XCTAssertTrue(context.summary.contains("Selected: nothing"))
    }

    // MARK: Undo

    private func state(_ project: StoryProject) -> StoryEditStep.State {
        .init(project: project, transition: .crossfade, shownLanguage: nil)
    }

    func testUndoKeepsWhatWasDoneByHandSince() throws {
        let project = story()
        var editor = editor(project)
        _ = try editor.apply(.length(scene: 1, seconds: 9))
        _ = try editor.apply(.addEmoji(scene: 1, EmojiEdit(emoji: "🦊")))
        let step = StoryEditStep(title: "Longer", before: state(project), after: state(editor.project))
        XCTAssertFalse(step.isEmpty)

        // Meanwhile the user edits the text and drags the new emoji.
        var now = state(editor.project)
        now.project.scenes[0].text = "My own words."
        now.project.scenes[0].stickers[0].setKey(StickerKey(size: 0.7), at: 0)
        step.undo(&now)
        XCTAssertEqual(now.project.scenes[0].duration, 4)
        XCTAssertEqual(now.project.scenes[0].text, "My own words.")
        XCTAssertTrue(now.project.scenes[0].stickers.isEmpty)

        step.redo(&now)
        XCTAssertEqual(now.project.scenes[0].duration, 9)
        XCTAssertEqual(now.project.scenes[0].text, "My own words.")
        XCTAssertEqual(now.project.scenes[0].stickers.map(\.emoji), ["🦊"])
    }

    func testUndoGoesBackToThePictureBeforeARecolourAndKeepsTheVariant() {
        let project = story()
        var painted = project
        let old = project.scenes[0].imageURL, new = URL(fileURLWithPath: "/tmp/scene-01-red.png")
        painted.scenes[0].variants = [old, new]
        painted.scenes[0].imageURL = new
        let step = StoryEditStep(title: "Red", before: state(project), after: state(painted))
        XCTAssertFalse(step.isEmpty)
        var now = state(painted)
        step.undo(&now)
        XCTAssertEqual(now.project.scenes[0].imageURL, old)
        XCTAssertEqual(now.project.scenes[0].variants, [old, new])
        step.redo(&now)
        XCTAssertEqual(now.project.scenes[0].imageURL, new)
    }

    func testTheAgentHearsThatAPartCanBeRecoloured() {
        let mask = PartMask(width: 2, height: 1, alpha: [255, 0])
        let context = editor(story(), scene: 0) {
            EditSelection(sceneID: $0.scenes[0].id, frame: CGRect(x: 0.25, y: 0.5, width: 0, height: 0),
                          labels: ["cloak"], mask: mask)
        }.context
        XCTAssertTrue(context.summary.contains("can be recolored"), context.summary)
    }

    func testUndoBringsBackARemovedEmojiAndItsPlaceInTheList() throws {
        var project = story()
        project.scenes[0].stickers = [SceneSticker(emoji: "🎈"), SceneSticker(emoji: "🌙"), SceneSticker(emoji: "⭐️")]
        var editor = editor(project)
        _ = try editor.apply(.removeEmoji(id: "e2"))
        var now = state(editor.project)
        StoryEditStep(title: "", before: state(project), after: now).undo(&now)
        XCTAssertEqual(now.project.scenes[0].stickers, project.scenes[0].stickers)
    }

    func testUndoTakesBackALanguage() {
        let project = story()
        var translated = project
        translated.languages = ["de"]
        translated.scenes[0].translations["de"] = "Ein Fuchs."
        var after = state(translated)
        after.shownLanguage = "de"
        var now = after
        now.project.scenes[1].translations["de"] = "Von Hand."
        StoryEditStep(title: "", before: state(project), after: after).undo(&now)
        XCTAssertEqual(now.project.languages, [])
        XCTAssertNil(now.shownLanguage)
        XCTAssertNil(now.project.scenes[0].translations["de"])
        XCTAssertEqual(now.project.scenes[1].translations["de"], "Von Hand.")
    }

    func testAnEditThatChangesNothingIsNotAStep() {
        let project = story()
        XCTAssertTrue(StoryEditStep(title: "", before: state(project), after: state(project)).isEmpty)
    }
}
