import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import StoryEngine

/// Builds a throwaway story folder with synthetic pictures: a dark gradient with one bright circle.
enum TestStory {
    static func makeFolder(texts: [String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("StoryEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let centres = [CGPoint(x: 0.25, y: 0.6), CGPoint(x: 0.7, y: 0.35), CGPoint(x: 0.5, y: 0.5)]
        for (index, text) in texts.enumerated() {
            let name = String(format: "%02d", index + 1)
            try writeImage(to: folder.appendingPathComponent("\(name).png"), circleAt: centres[index % centres.count])
            try text.write(to: folder.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        }
        return folder
    }

    static func writeImage(to url: URL, circleAt centre: CGPoint, size: CGSize = CGSize(width: 1600, height: 1000)) throws {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let gradient = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 0.05, green: 0.08, blue: 0.2, alpha: 1),
            CGColor(red: 0.15, green: 0.1, blue: 0.3, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        let radius = size.height * 0.15
        context.setFillColor(CGColor(red: 1, green: 0.8, blue: 0.2, alpha: 1))
        context.fillEllipse(in: CGRect(x: centre.x * size.width - radius, y: centre.y * size.height - radius,
                                       width: radius * 2, height: radius * 2))
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw StoryError.unreadableImage(url) }
    }

    static func project(texts: [String], durations: [Double?]? = nil) -> StoryProject {
        let scenes = texts.enumerated().map { index, text in
            StoryScene(imageURL: URL(fileURLWithPath: "/tmp/\(index).png"), text: text,
                       duration: durations?[index])
        }
        return StoryProject(title: "Test", folderURL: URL(fileURLWithPath: "/tmp"), scenes: scenes)
    }
}
