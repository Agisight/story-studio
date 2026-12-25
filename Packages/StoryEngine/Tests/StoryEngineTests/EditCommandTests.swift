import CoreGraphics
import Foundation
import XCTest
@testable import StoryEngine

final class EditCommandTests: XCTestCase {
    func testReadsAnAnswerWrappedInThinkingAndACodeFence() throws {
        let plan = try EditPlan.parse("""
            <think>{"do":"stop"} maybe?</think>
            Sure!
            ```json
            {"say": "Готово.", "edits": [
              {"do": "camera", "scene": "2", "move": "in"},
              {"do": "length", "seconds": "6,5"},
            ]}
            ```
            """)
        XCTAssertEqual(plan.say, "Готово.")
        XCTAssertEqual(plan.commands, [.camera(scene: 2, .pushIn), .length(scene: nil, seconds: 6.5)])
        XCTAssertEqual(plan.skipped, [])
    }

    func testAnswerWithoutJSONIsJustSaid() throws {
        XCTAssertEqual(try EditPlan.parse("Какую сцену изменить?"), EditPlan(say: "Какую сцену изменить?"))
    }

    func testBrokenJSONIsAnError() {
        XCTAssertThrowsError(try EditPlan.parse(#"{"say": "ok", "edits": [{"do": }"#))
        XCTAssertThrowsError(try EditPlan.parse("  "))
    }

    func testUnknownEditsAreSkippedAndTheRestIsKept() throws {
        let plan = try EditPlan.parse(#"{"say":"","edits":[{"do":"delete_everything"},{"do":"play"},{"do":"text","text":" "}]}"#)
        XCTAssertEqual(plan.commands, [.play])
        XCTAssertEqual(plan.skipped.count, 2)
    }

    func testSceneZeroIsTheWholeStory() throws {
        let plan = try EditPlan.parse("""
            {"edits":[{"do":"transition","scene":0,"style":"fade-black"},
                      {"do":"transition","scene":"all","style":"push"},
                      {"do":"add_sound","scene":0,"query":"calm piano"},
                      {"do":"add_music","query":"calm piano","volume":0.2},
                      {"do":"remove_sound"}]}
            """)
        XCTAssertEqual(plan.commands, [
            .transition(.story, .fadeBlack), .transition(.story, .push),
            .addSound(.story, query: "calm piano", volume: nil), .addSound(.story, query: "calm piano", volume: 0.2),
            .removeSound(.scene(nil)),
        ])
    }

    /// The agents copy these lines, so the app must understand every one of them.
    func testEveryCommandInThePromptIsUnderstood() throws {
        // One level of nesting: draw_story lists its scenes as objects.
        let examples = EditPrompt.commands.matches(of: #/\{"do"(?:[^{}]|\{[^{}]*\})*\}/#).map { String($0.output) }
        XCTAssertGreaterThan(examples.count, 15)
        for example in examples {
            let value = try XCTUnwrap(JSONValue(example), example)
            XCTAssertNotNil(EditCommand(value), example)
        }
        for style in ["crossfade", "fade-black", "push", "cut"] {
            XCTAssertNotNil(TransitionStyle(spoken: style), style)
        }
        for motion in ["still", "pop_in", "bounce", "float_across", "spin", "fade"] {
            XCTAssertNotNil(StickerPreset(spoken: motion), motion)
        }
    }

    func testEmojiKeepsItsWholeCharacter() throws {
        let plan = try EditPlan.parse(#"{"edits":[{"do":"add_emoji","emoji":"👩🏽‍🚀 astronaut","motion":"pop_in"}]}"#)
        XCTAssertEqual(plan.commands, [.addEmoji(scene: nil, EmojiEdit(emoji: "👩🏽‍🚀", motion: .popIn))])
    }

    func testShortPhrasesNeedNoAgent() {
        XCTAssertEqual(EditCommand.quick("Отмени."), .undo)
        XCTAssertEqual(EditCommand.quick("Undo that!"), .undo)
        XCTAssertEqual(EditCommand.quick("стоп"), .stop)
        XCTAssertNil(EditCommand.quick("отмени звук во второй сцене"))
        XCTAssertNil(EditCommand.quick(""))
    }

    func testWholeNumbersStayWholeInJSON() {
        let value: JSONValue = ["rate": 24000, "gain": 0.5, "on": true, "url": "a/b"]
        XCTAssertEqual(value.description, #"{"gain":0.5,"on":true,"rate":24000,"url":"a/b"}"#)
    }
}
