import CoreImage
import XCTest
@testable import StoryEngine

final class StickerTests: XCTestCase {
    private func key(_ t: Double, x: Double, size: Double = 0.2, opacity: Double = 1) -> StickerKey {
        StickerKey(time: t, position: CGPoint(x: x, y: 0.5), size: size, opacity: opacity)
    }

    func testHoldsBeforeFirstAndAfterLastPoint() {
        let sticker = SceneSticker(emoji: "🦊", keys: [key(0.2, x: 0.1), key(0.8, x: 0.9)], curve: .linear)
        XCTAssertEqual(sticker.value(at: 0).position.x, 0.1, accuracy: 1e-9)
        XCTAssertEqual(sticker.value(at: 1).position.x, 0.9, accuracy: 1e-9)
        XCTAssertEqual(sticker.value(at: 0.5).position.x, 0.5, accuracy: 1e-9)
    }

    func testEveryCurvePassesThroughItsPoints() {
        for curve in StickerCurve.allCases {
            let sticker = SceneSticker(emoji: "⭐️", keys: [key(0, x: 0.1), key(0.3, x: 0.7), key(1, x: 0.2)],
                                       curve: curve)
            for point in sticker.keys {
                XCTAssertEqual(sticker.value(at: point.time).position.x, point.position.x, accuracy: 1e-9, "\(curve)")
            }
        }
    }

    func testEaseStopsAtPoints() {
        let sticker = SceneSticker(emoji: "⭐️", keys: [key(0, x: 0), key(1, x: 1)], curve: .easeInOut)
        // Slow start: after 10% of the time it has moved much less than 10% of the way.
        XCTAssertLessThan(sticker.value(at: 0.1).position.x, 0.05)
    }

    func testEditingAtPlayheadAddsOrReusesAPoint() {
        var sticker = SceneSticker(emoji: "🎈", keys: [key(0, x: 0.2), key(1, x: 0.8)], curve: .linear)
        let index = sticker.keyIndex(at: 0.5, tolerance: 0.01)
        XCTAssertEqual(sticker.keys.count, 3)
        XCTAssertEqual(index, 1)
        // The new point starts where the emoji already was, so nothing jumps.
        XCTAssertEqual(sticker.keys[1].position.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(sticker.keyIndex(at: 0.505, tolerance: 0.01), 1)
        XCTAssertEqual(sticker.keys.count, 3)

        sticker.removeKey(at: 1)
        sticker.removeKey(at: 0)
        sticker.removeKey(at: 0)
        XCTAssertEqual(sticker.keys.count, 1, "the last point stays")
    }

    func testSmoothPathKeepsOpacityInRange() {
        let sticker = SceneSticker(emoji: "💥", keys: [key(0, x: 0.5, opacity: 0), key(0.1, x: 0.5, opacity: 1),
                                                       key(0.2, x: 0.5, opacity: 1), key(0.3, x: 0.5, opacity: 0)])
        for step in 0...100 {
            let opacity = sticker.value(at: Double(step) / 100).opacity
            XCTAssertTrue((0...1).contains(opacity))
        }
    }

    func testPresetsStartFromTheEmojiPosition() {
        for preset in StickerPreset.allCases {
            var sticker = SceneSticker(emoji: "🐸", keys: [key(0, x: 0.3)])
            preset.apply(to: &sticker)
            XCTAssertFalse(sticker.keys.isEmpty)
            if preset != .floatAcross {
                XCTAssertEqual(sticker.keys[0].position.x, 0.3, accuracy: 1e-9, "\(preset)")
            }
        }
    }

    func testStickersSurviveSceneJSON() throws {
        let folder = try TestStory.makeFolder(texts: ["A fox."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        project.scenes[0].stickers = [
            SceneSticker(emoji: "🦊", keys: [key(0, x: 0.25), StickerKey(time: 1, position: CGPoint(x: 0.75, y: 0.3),
                                                                        size: 0.4, rotation: 30, opacity: 0.5)],
                         curve: .easeInOut),
        ]
        try StoryLoader.saveManifest(project)
        let loaded = try StoryLoader.load(folder: folder).scenes[0].stickers
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].emoji, "🦊")
        XCTAssertEqual(loaded[0].curve, .easeInOut)
        XCTAssertEqual(loaded[0].keys, project.scenes[0].stickers[0].keys)
    }

    func testEmojiIsDrawnIntoTheFrame() throws {
        let folder = try TestStory.makeFolder(texts: ["A fox."])
        defer { try? FileManager.default.removeItem(at: folder) }
        var project = try StoryLoader.load(folder: folder)
        let prepared = [PreparedScene(image: try ImageLoader.load(project.scenes[0].imageURL, maxPixelSize: 2048),
                                      thumbnail: try ImageLoader.load(project.scenes[0].imageURL, maxPixelSize: 200),
                                      focus: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2))]
        var settings = RenderSettings()
        settings.burnInSubtitles = false
        let context = CIContext()
        let plain = try XCTUnwrap(FrameComposer(project: project, prepared: prepared, format: .landscape16x9,
                                                settings: settings).cgImage(at: 1, context: context))

        // A big white heart in the top-left corner, away from the picture's bright circle.
        project.scenes[0].stickers = [SceneSticker(emoji: "🤍", keys: [StickerKey(position: CGPoint(x: 0.15, y: 0.75),
                                                                                    size: 0.3)])]
        let withEmoji = try XCTUnwrap(FrameComposer(project: project, prepared: prepared, format: .landscape16x9,
                                                    settings: settings).cgImage(at: 1, context: context))
        let x = Int(0.15 * 1920), y = Int((1 - 0.75) * 1080)
        XCTAssertGreaterThan(brightness(withEmoji, x: x, y: y), brightness(plain, x: x, y: y) + 0.3)
    }

    /// 0…1 brightness of one pixel; `y` counts from the top.
    private func brightness(_ image: CGImage, x: Int, y: Int) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Double(pixel[0]) + Double(pixel[1]) + Double(pixel[2])) / (3 * 255)
    }
}
