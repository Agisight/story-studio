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
        XCTAssertEqual(FoundObject.labels(from: [("mammal", 0.96), ("animal", 0.97), ("zebra", 0.93), ("grass", 0.4), ("sky", 0.1)]),
                       ["zebra", "animal", "mammal", "grass"])
        XCTAssertEqual(FoundObject.labels(from: [("outdoor", 0.9), ("tree", 0.5)]), ["outdoor", "tree"])
        XCTAssertEqual(FoundObject.labels(from: [("cat", 0.2)]), [])
    }

    func testClicksOnTheVeryEdgeAreSafe() {
        for x in [0.0, 1.0] { for y in [0.0, 1.0] { _ = map.bounds(at: CGPoint(x: x, y: y)) } }
    }
}
