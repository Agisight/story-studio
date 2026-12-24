import CoreGraphics
import XCTest
@testable import StoryEngine

final class PicturePartsTests: XCTestCase {
    /// 200 × 100: an olive "cloak" on the left with soft folds (lightness waves), a teal "dress" on the right,
    /// a dark strap between them.
    private func picture() -> CGImage {
        let width = 200, height = 100
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 4
                let colour: (Double, Double, Double)
                if x < 95 {
                    let fold = 0.75 + 0.25 * sin(Double(x) / 6)
                    colour = (150 * fold, 155 * fold, 95 * fold)
                } else if x < 105 {
                    colour = (90, 55, 30)
                } else {
                    colour = (40, 95, 95)
                }
                pixels[index] = UInt8(colour.0)
                pixels[index + 1] = UInt8(colour.1)
                pixels[index + 2] = UInt8(colour.2)
            }
        }
        return RGBAImage(pixels: pixels, width: width, height: height).cgImage!
    }

    func testAClickSelectsOnlyThePartWithItsFolds() throws {
        let image = picture()
        let cloak = try XCTUnwrap(PartFinder.part(at: CGPoint(x: 0.2, y: 0.5), in: image, objects: nil))
        let bounds = try XCTUnwrap(cloak.bounds)
        XCTAssertEqual(bounds.minX, 0, accuracy: 0.02)
        XCTAssertEqual(bounds.maxX, 0.475, accuracy: 0.03)
        XCTAssertEqual(bounds.height, 1, accuracy: 0.02)
        XCTAssertTrue(cloak.contains(CGPoint(x: 0.4, y: 0.2)), "the darker folds belong to the cloak")
        XCTAssertFalse(cloak.contains(CGPoint(x: 0.8, y: 0.5)), "the dress is another part")

        let dress = try XCTUnwrap(PartFinder.part(at: CGPoint(x: 0.8, y: 0.5), in: image, objects: nil))
        XCTAssertEqual(try XCTUnwrap(dress.bounds).minX, 0.525, accuracy: 0.03)
        XCTAssertEqual(cloak.union(dress).coverage, cloak.coverage + dress.coverage, accuracy: 0.001)
    }

    func testThePartStaysInsideTheClickedObject() throws {
        // Vision says only the top half is the object.
        var labels = [UInt8](repeating: 0, count: 200 * 100)
        for index in 0..<(200 * 50) { labels[index] = 1 }
        let objects = ObjectMap(width: 200, height: 100, pixels: labels)
        let part = try XCTUnwrap(PartFinder.part(at: CGPoint(x: 0.2, y: 0.8), in: picture(), objects: objects))
        XCTAssertEqual(try XCTUnwrap(part.bounds).minY, 0.5, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(PartFinder.object(at: CGPoint(x: 0.9, y: 0.9), objects: objects)).coverage, 0.5,
                       accuracy: 0.001)
    }

    func testSmallHolesAreFilled() {
        // A ring of 5 × 5 with a 1-pixel hole, and an open gap at the edge.
        var inside = [Bool](repeating: false, count: 7 * 7)
        for y in 1...5 { for x in 1...5 { inside[y * 7 + x] = true } }
        inside[3 * 7 + 3] = false
        PartFinder.fillSmallHoles(&inside, width: 7, height: 7)
        XCTAssertTrue(inside[3 * 7 + 3])
        XCTAssertFalse(inside[0])
    }

    func testRecolouringKeepsTheShading() throws {
        let image = picture()
        let cloak = try XCTUnwrap(PartFinder.part(at: CGPoint(x: 0.2, y: 0.5), in: image, objects: nil))
        let red = try XCTUnwrap(PaintColor(spoken: "red"))
        let painted = try XCTUnwrap(Recolorer.recolor(image, part: cloak, to: red))
        let before = try XCTUnwrap(RGBAImage(image)), after = try XCTUnwrap(RGBAImage(painted))
        func lab(_ picture: RGBAImage, _ x: Int, _ y: Int = 50) -> Lab {
            let index = (y * picture.width + x) * 4
            return Lab(red: picture.pixels[index], green: picture.pixels[index + 1], blue: picture.pixels[index + 2])
        }
        // x = 9 is a light fold, x = 28 a dark one.
        let light = lab(after, 9), dark = lab(after, 28)
        XCTAssertGreaterThan(light.a, 25, "the cloak is red now")
        XCTAssertGreaterThan(light.l, dark.l + 5, "folds stay lighter and darker")
        XCTAssertGreaterThan(lab(before, 9).l, lab(before, 28).l)
        XCTAssertEqual(lab(after, 180), lab(before, 180), "the dress doesn't change")
    }

    func testColourNames() {
        XCTAssertEqual(PaintColor(spoken: "red")?.name, "red")
        XCTAssertEqual(PaintColor(spoken: "Dark Red")?.name, "dark red")
        XCTAssertEqual(PaintColor(spoken: "красным")?.name, "red")
        XCTAssertEqual(PaintColor(spoken: "в синий")?.name, "blue")
        XCTAssertEqual(PaintColor(spoken: "бордовый")?.name, "dark red")
        XCTAssertEqual(PaintColor(spoken: "тёмнозелёный")?.name, "dark green")
        XCTAssertEqual(PaintColor(spoken: "#8A2BE2")?.red, 0x8A)
        XCTAssertNil(PaintColor(spoken: "loud"))
        XCTAssertNil(PaintColor(spoken: "белка"), "a squirrel isn't white")
        XCTAssertEqual(PaintColor(spoken: "фиолетовую")?.name, "purple")
    }

    func testShortColourPhrasesNeedNoAgent() {
        XCTAssertEqual(EditCommand.quickPaint("Сделай красным")?.colourName, "red")
        XCTAssertEqual(EditCommand.quickPaint("перекрась в тёмно-синий")?.colourName, "navy")
        XCTAssertEqual(EditCommand.quickPaint("make it dark green")?.colourName, "dark green")
        XCTAssertEqual(EditCommand.quickPaint("жёлтый")?.colourName, "yellow")
        XCTAssertNil(EditCommand.quickPaint("сделай камеру ближе"))
        XCTAssertNil(EditCommand.quickPaint("добавь красный шарик и пусть он летит над лесом"))
    }

    func testTheAgentCanAskForARecolour() throws {
        let plan = try EditPlan.parse(##"{"say":"ok","edits":[{"do":"recolor","color":"#112233"},{"do":"recolor","color":"plaid"}]}"##)
        XCTAssertEqual(plan.commands.count, 1)
        XCTAssertEqual(plan.skipped.count, 1)
        XCTAssertTrue(EditPrompt.instructions.contains(#""do":"recolor""#))
    }
}

private extension EditCommand {
    var colourName: String? {
        if case .recolor(let colour) = self { return colour.name }
        return nil
    }
}

private extension RGBAImage {
    init(pixels: [UInt8], width: Int, height: Int) {
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        self.init(image)!
    }
}
