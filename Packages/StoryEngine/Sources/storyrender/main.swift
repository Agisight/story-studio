import Foundation
import StoryEngine

let usage = """
Usage: storyrender <story-folder> [--out <folder>] [--formats 16x9,9x16] [--fps 30]
                   [--transition crossfade|fade-black|push|cut] [--no-subtitles]

Renders every scene of the folder into MP4 files (default output: <story-folder>/Export).
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let folderArgument = arguments.first, !folderArgument.hasPrefix("-") else { fail(usage) }
arguments.removeFirst()

let folder = URL(fileURLWithPath: folderArgument, isDirectory: true).standardizedFileURL
var outputFolder = folder.appendingPathComponent("Export", isDirectory: true)
var formats = OutputFormat.allCases
var settings = RenderSettings()

while !arguments.isEmpty {
    let option = arguments.removeFirst()
    if option == "--no-subtitles" {
        settings.burnInSubtitles = false
        continue
    }
    guard !arguments.isEmpty else { fail("Missing value for \(option)\n\n\(usage)") }
    let value = arguments.removeFirst()
    switch option {
    case "--out":
        outputFolder = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
    case "--formats":
        formats = value.split(separator: ",").compactMap { OutputFormat(rawValue: String($0)) }
        if formats.isEmpty { fail("Unknown formats: \(value)") }
    case "--fps":
        guard let fps = Int(value), (1...120).contains(fps) else { fail("Bad fps: \(value)") }
        settings.fps = fps
    case "--transition":
        guard let style = TransitionStyle(rawValue: value) else { fail("Unknown transition: \(value)") }
        settings.transition = style
    default:
        fail("Unknown option \(option)\n\n\(usage)")
    }
}

do {
    let project = try StoryLoader.load(folder: folder)
    print("“\(project.title)”: \(project.scenes.count) scenes")
    let prepared = try await StoryRenderer.prepare(project)
    for (index, scene) in prepared.enumerated() {
        let focus = scene.focus.map { String(format: "x %.2f y %.2f w %.2f h %.2f", $0.minX, $0.minY, $0.width, $0.height) }
        print("  scene \(index + 1): focus \(focus ?? "none, centre")")
    }
    let duration = Timeline(project: project, settings: settings).duration
    print(String(format: "Duration %.1f s, rendering %@…", duration, formats.map(\.title).joined(separator: ", ")))

    let results = try await StoryRenderer.export(project: project, prepared: prepared, formats: formats,
                                                 outputFolder: outputFolder, settings: settings) { value in
        print(String(format: "\r  %3.0f%%", value * 100), terminator: "")
        fflush(stdout)
    }
    print()
    for result in results {
        print(result.videoURL.path)
        if let srt = result.subtitlesURL { print(srt.path) }
    }
} catch {
    fail("Error: \(error.localizedDescription)")
}
