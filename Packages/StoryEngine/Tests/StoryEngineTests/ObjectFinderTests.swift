import CoreGraphics
import XCTest
@testable import StoryEngine

final class ObjectFinderTests: XCTestCase {
    /// 100 × 50 pixels: object 1 at the top left, object 2 at the bottom right.
    private let map: ObjectMap = {
        var pixels = [UInt8](repeating: 0, count: 100 * 50)
        for row in 0..<10 { for column in 0..<20 { pixels[row * 100 + column] = 1 } }
        for row in 40..<50 { for column in 60..<100 { pixels[row * 100 + column] = 2 } }
        return ObjectMap(width: 100, height: 50, pixels: pixels)
    }()

    func testFindsTheObjectUnderTheClick() throws {
        let topLeft = try XCTUnwrap(map.bounds(at: CGPoint(x: 0.1, y: 0.95)))
        XCTAssertEqual(topLeft.minX, 0, accuracy: 1e-9)
        XCTAssertEqual(topLeft.minY, 0.8, accuracy: 1e-9)
        XCTAssertEqual(topLeft.width, 0.2, accuracy: 1e-9)
        XCTAssertEqual(topLeft.height, 0.2, accuracy: 1e-9)

        let bottomRight = try XCTUnwrap(map.bounds(at: CGPoint(x: 0.99, y: 0.01)))
        XCTAssertEqual(bottomRight.minX, 0.6, accuracy: 1e-9)
        XCTAssertEqual(bottomRight.minY, 0, accuracy: 1e-9)
    }

    func testAClickJustBesideAnObjectCounts() {
        XCTAssertNotNil(map.bounds(at: CGPoint(x: 0.215, y: 0.9)))
        XCTAssertNil(map.bounds(at: CGPoint(x: 0.4, y: 0.5)))
    }

    func testTheMostExactWordComesFirst() {
        func labels(_ words: String..., less: [(String, Float)] = []) -> [String] {
            FoundObject.labels(from: words.map { ($0, 0.97) } + less.map { (word: $0.0, confidence: $0.1) })
        }
        XCTAssertEqual(labels("animal", "canine", "dog", "mammal"), ["dog", "canine", "mammal", "animal"])
        XCTAssertEqual(labels("animal", "bird", "eagle", "raptor"), ["eagle", "raptor", "bird", "animal"])
        XCTAssertEqual(labels("animal", "mammal", "ungulates", "zebra", less: [("sky", 0.41), ("grass", 0.1)]),
                       ["zebra", "ungulates", "mammal", "animal", "sky"])
        XCTAssertEqual(labels("animal", "bird", less: [("grass", 0.5)]), ["bird", "animal", "grass"])
        // Words that only Vision's vocabulary has as classes: "brass music", "berry", "automobile".
        XCTAssertEqual(labels("brass music", "music", "musical instrument", "trumpet").first, "trumpet")
        XCTAssertEqual(labels("berry", "food", "fruit", "strawberry").first, "strawberry")
        XCTAssertEqual(labels("automobile", "bus", "machine", "vehicle").first, "bus")
        XCTAssertEqual(FoundObject.labels(from: [("cat", 0.2)]), [])
    }

    func testClicksOnTheVeryEdgeAreSafe() {
        for x in [0.0, 1.0] { for y in [0.0, 1.0] { _ = map.bounds(at: CGPoint(x: x, y: y)) } }
    }
}
