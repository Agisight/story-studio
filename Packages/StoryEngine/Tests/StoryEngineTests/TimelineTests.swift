import XCTest
@testable import StoryEngine

final class TimelineTests: XCTestCase {
    func testScenesOverlapByTransition() {
        var settings = RenderSettings()
        settings.transitionDuration = 1
        let project = TestStory.project(texts: ["A", "B", "C"], durations: [5, 4, 6])
        let timeline = Timeline(project: project, settings: settings)

        XCTAssertEqual(timeline.scenes.map(\.start), [0, 4, 7])
        XCTAssertEqual(timeline.duration, 13, accuracy: 0.001)
        XCTAssertEqual(timeline.scenes[0].transitionDuration, 0)
        XCTAssertEqual(timeline.sceneIndex(at: 4.5), 1)
        XCTAssertEqual(timeline.sceneIndex(at: 3.9), 0)
    }

    func testCutHasNoOverlap() {
        var project = TestStory.project(texts: ["A", "B"], durations: [3, 3])
        project.scenes[1].transition = .cut
        let timeline = Timeline(project: project, settings: RenderSettings())
        XCTAssertEqual(timeline.scenes[1].start, 3)
        XCTAssertEqual(timeline.duration, 6)
    }

    func testShortScenesAreStretchedAroundTransitions() {
        var settings = RenderSettings()
        settings.transitionDuration = 1
        let timeline = Timeline(project: TestStory.project(texts: ["A", "B", "C"], durations: [1, 1, 1]),
                                settings: settings)
        XCTAssertGreaterThanOrEqual(timeline.scenes[1].duration, 3)
    }

    func testAutoDurationGrowsWithText() {
        let settings = RenderSettings()
        XCTAssertEqual(Timeline.autoDuration(for: "Hi", settings: settings), settings.minSceneDuration)
        let long = String(repeating: "word ", count: 40)
        XCTAssertGreaterThan(Timeline.autoDuration(for: long, settings: settings), settings.minSceneDuration)
    }

    func testCuesAreOrderedAndDoNotOverlap() {
        let project = TestStory.project(texts: [
            "Жил-был кот. Он любил смотреть на звёзды. Каждую ночь он поднимался на крышу и ждал, когда упадёт хотя бы одна.",
            "",
            "One night a star fell into the garden.",
        ])
        let timeline = Timeline(project: project, settings: RenderSettings())
        XCTAssertFalse(timeline.cues.isEmpty)
        XCTAssertFalse(timeline.cues.contains { $0.sceneIndex == 1 })
        for (previous, next) in zip(timeline.cues, timeline.cues.dropFirst()) {
            XCTAssertLessThanOrEqual(previous.end, next.start + 0.0001)
        }
        for cue in timeline.cues {
            XCTAssertLessThan(cue.start, cue.end)
            XCTAssertGreaterThanOrEqual(cue.start, 0)
            XCTAssertLessThanOrEqual(cue.end, timeline.duration)
        }
    }
}

final class SubtitleTests: XCTestCase {
    func testLongTextIsSplitIntoShortCues() {
        let text = "Это очень длинное предложение, в котором так много слов, что оно никак не поместится в две строки субтитров на экране телефона и должно быть разделено."
        let chunks = SubtitleSplitter.chunks(from: text)
        XCTAssertGreaterThan(chunks.count, 1)
        XCTAssertTrue(chunks.allSatisfy { $0.count <= SubtitleSplitter.maxCharacters })
        XCTAssertEqual(chunks.joined(separator: " "), text)
    }

    func testShortSentencesAreMerged() {
        XCTAssertEqual(SubtitleSplitter.chunks(from: "Hello. Bye."), ["Hello. Bye."])
        XCTAssertEqual(SubtitleSplitter.chunks(from: "  \n "), [])
    }

    func testSRTFormat() {
        let cues = [SubtitleCue(sceneIndex: 0, start: 0.2, end: 3725.5, text: "Hi")]
        XCTAssertEqual(SRTWriter.string(for: cues), "1\n00:00:00,200 --> 01:02:05,500\nHi\n")
    }
}

final class CameraTests: XCTestCase {
    func testCropKeepsAspectAndStaysInsideImage() {
        let imageSize = CGSize(width: 4000, height: 3000)
        let focus = CGRect(x: 0.85, y: 0.05, width: 0.1, height: 0.1)
        for format in OutputFormat.allCases {
            let path = CameraPlanner.path(imageSize: imageSize, aspect: format.aspect, focus: focus, move: .pushIn)
            for rect in [path.start, path.end, path.rect(at: 0.5)] {
                XCTAssertEqual(rect.width / rect.height, format.aspect, accuracy: 0.001)
                XCTAssertGreaterThanOrEqual(rect.minX, -0.001)
                XCTAssertGreaterThanOrEqual(rect.minY, -0.001)
                XCTAssertLessThanOrEqual(rect.maxX, imageSize.width + 0.001)
                XCTAssertLessThanOrEqual(rect.maxY, imageSize.height + 0.001)
            }
            XCTAssertLessThan(path.end.width, path.start.width, "push in should end closer")
        }
    }

    func testPushInEndsOnSubject() {
        let imageSize = CGSize(width: 1920, height: 1080)
        let focus = CGRect(x: 0.2, y: 0.5, width: 0.15, height: 0.2)
        let path = CameraPlanner.path(imageSize: imageSize, aspect: 16 / 9, focus: focus, move: .pushIn)
        let subject = CGPoint(x: focus.midX * imageSize.width, y: focus.midY * imageSize.height)
        XCTAssertTrue(path.end.contains(subject))
        XCTAssertEqual(path.rect(at: 0).minX, path.start.minX, accuracy: 0.001)
        XCTAssertEqual(path.rect(at: 1).width, path.end.width, accuracy: 0.001)
        XCTAssertEqual(path.rect(at: 1).minY, path.end.minY, accuracy: 0.001)
    }

    func testPullOutIsReversedPushIn() {
        let size = CGSize(width: 1000, height: 1000)
        let pushIn = CameraPlanner.path(imageSize: size, aspect: 9 / 16, focus: nil, move: .pushIn)
        let pullOut = CameraPlanner.path(imageSize: size, aspect: 9 / 16, focus: nil, move: .pullOut)
        XCTAssertEqual(pushIn.start, pullOut.end)
        XCTAssertEqual(pushIn.end, pullOut.start)
    }
}
