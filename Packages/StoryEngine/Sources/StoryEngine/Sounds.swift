import Foundation

/// The licence of a sound. Only licences that allow use in a video without asking are kept:
/// CC0, the Public Domain Mark and CC BY (credit the author). NonCommercial, NoDerivatives,
/// ShareAlike and Sampling+ sounds are left out of search results.
public struct SoundLicense: Codable, Hashable, Sendable {
    /// "cc0", "pdm" or "by".
    public var code: String
    /// "4.0", "3.0"; nil when unknown.
    public var version: String?
    public var url: URL?

    public init(code: String, version: String? = nil, url: URL? = nil) {
        self.code = code
        self.version = version
        self.url = url
    }

    public static let allowedCodes: Set<String> = ["cc0", "pdm", "by"]

    /// A sound made on this Mac by Stable Audio 3: Stability AI's Community License gives the output to the
    /// user (free under 1 million dollars of yearly revenue), so it needs no credit like CC BY does.
    public static let generated = SoundLicense(code: "generated", version: nil,
                                               url: URL(string: "https://stability.ai/community-license-agreement"))

    /// Music made by Google's Lyria through the Gemini API (paid, with the user's own key). Google doesn't
    /// claim the output; every track carries an inaudible SynthID watermark.
    public static let lyria = SoundLicense(code: "lyria", version: nil,
                                           url: URL(string: "https://ai.google.dev/gemini-api/terms"))

    public var isGenerated: Bool { code == "generated" || code == "lyria" }

    public var needsAttribution: Bool { code == "by" }

    /// "CC0 1.0", "CC BY 4.0", "Public Domain".
    public var name: String {
        switch code {
        case "cc0": "CC0" + (version.map { " \($0)" } ?? "")
        case "pdm": "Public Domain"
        case "generated": "Stability AI Community License"
        case "lyria": "Gemini API Terms"
        default: "CC BY" + (version.map { " \($0)" } ?? "")
        }
    }

    /// Short badge text: "CC0", "PD", "CC BY".
    public var badge: String {
        switch code {
        case "cc0": "CC0"
        case "pdm": "PD"
        case "generated", "lyria": "AI"
        default: "CC BY"
        }
    }

    /// Reads a Creative Commons deed URL, as Freesound gives it:
    /// "http://creativecommons.org/publicdomain/zero/1.0/" → CC0 1.0,
    /// "https://creativecommons.org/licenses/by/4.0/" → CC BY 4.0. Anything else (by-nc, sampling+) → nil.
    public init?(deedURL: String) {
        let parts = deedURL.lowercased().split(separator: "/").map(String.init)
        if let zero = parts.firstIndex(of: "zero"), parts.contains("publicdomain") {
            self.init(code: "cc0", version: parts[safe: zero + 1], url: URL(string: deedURL))
        } else if parts.contains("mark"), parts.contains("publicdomain") {
            self.init(code: "pdm", version: nil, url: URL(string: deedURL))
        } else if let licenses = parts.firstIndex(of: "licenses"), parts[safe: licenses + 1] == "by" {
            self.init(code: "by", version: parts[safe: licenses + 2], url: URL(string: deedURL))
        } else {
            return nil
        }
    }
}

/// Who made a sound and where it came from: shown in the app and written to the credits file.
public struct SoundCredit: Codable, Hashable, Sendable {
    public var title: String
    public var author: String
    /// "Freesound", "Jamendo", "Wikimedia Commons".
    public var source: String
    public var pageURL: URL?
    public var license: SoundLicense

    public init(title: String, author: String, source: String, pageURL: URL?, license: SoundLicense) {
        self.title = title
        self.author = author
        self.source = source
        self.pageURL = pageURL
        self.license = license
    }

    /// "“Rain on window” by jsmith (https://freesound.org/s/123/), CC BY 4.0 https://creativecommons.org/licenses/by/4.0/"
    public var line: String {
        var text = "“\(title)”"
        if !author.isEmpty { text += " by \(author)" }
        text += pageURL.map { " (\(source): \($0.absoluteString))" } ?? " (\(source))"
        text += ", \(license.name)"
        if let url = license.url { text += " \(url.absoluteString)" }
        return text
    }
}

/// A sound under a scene, or the music under the whole story.
public struct SceneSound: Identifiable, Equatable, Sendable {
    public var id = UUID()
    /// The downloaded file, inside the story's `Sounds` folder.
    public var fileURL: URL
    public var duration: Double
    /// 0...1
    public var volume: Double
    /// Repeats until the scene (or the story) ends; otherwise plays once.
    public var loops: Bool
    /// Seconds after the scene starts.
    public var delay: Double = 0
    public var credit: SoundCredit

    public init(fileURL: URL, duration: Double, volume: Double, loops: Bool, delay: Double = 0, credit: SoundCredit) {
        self.fileURL = fileURL
        self.duration = duration
        self.volume = volume
        self.loops = loops
        self.delay = delay
        self.credit = credit
    }
}

/// The credits file written next to the videos: every sound with its author and licence.
public enum SoundCredits {
    static let generatedNote = """
        Sounds under the Stability AI Community License were generated on this Mac with Stable Audio 3 \
        (Stability AI), from the text in quotes.

        """
    static let lyriaNote = """
        Music under the Gemini API Terms was generated with Lyria (Google) from the text in quotes; \
        it carries Google's SynthID watermark.

        """

    public static func text(for project: StoryProject) -> String? {
        var seen: Set<String> = []
        var lines: [String] = []
        let all = (project.music.map { [$0] } ?? []) + project.scenes.flatMap(\.sounds)
        for sound in all where seen.insert(sound.credit.line).inserted {
            lines.append("- " + sound.credit.line)
        }
        guard !lines.isEmpty else { return nil }
        return """
            Sounds in “\(project.title)”

            \(lines.joined(separator: "\n"))

            CC BY sounds are used under the Creative Commons Attribution licence: the author is credited above. \
            CC0 and Public Domain sounds need no credit; they are listed to say thanks.
            \(all.contains { $0.credit.license.code == "generated" } ? generatedNote : "")\
            \(all.contains { $0.credit.license.code == "lyria" } ? lyriaNote : "")
            """
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
