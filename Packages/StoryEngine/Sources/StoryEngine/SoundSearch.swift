import AVFoundation
import Foundation
import NaturalLanguage

/// Effects (a door, rain, a cat) or music.
public enum SoundKind: String, CaseIterable, Identifiable, Sendable {
    case effect, music

    public var id: String { rawValue }
    public var title: String { self == .effect ? "Effects" : "Music" }
}

/// Where sounds are found. Both have a public API and say which licence every sound has.
public enum SoundSource: String, CaseIterable, Identifiable, Sendable {
    /// freesound.org: the biggest open sound library. Needs a free API key.
    case freesound
    /// openverse.org (WordPress): openly licensed audio from Jamendo, Wikimedia Commons, Freesound and
    /// others. No key, but few searches per hour without one.
    case openverse

    public var id: String { rawValue }
    public var title: String { self == .freesound ? "Freesound" : "Openverse" }
}

/// One search hit.
public struct SoundResult: Identifiable, Hashable, Sendable {
    /// "freesound:123", "openverse:5b0c…"
    public let id: String
    public let source: SoundSource
    public let duration: Double
    /// MP3 (or another format AVFoundation plays) that can be streamed for listening and downloaded.
    public let audioURL: URL
    public let fileExtension: String
    public let credit: SoundCredit

    public init(id: String, source: SoundSource, duration: Double, audioURL: URL, fileExtension: String,
                credit: SoundCredit) {
        self.id = id
        self.source = source
        self.duration = duration
        self.audioURL = audioURL
        self.fileExtension = fileExtension
        self.credit = credit
    }
}

public enum SoundSearchError: LocalizedError {
    case needsKey
    case badKey
    case busy(retryIn: Int)
    case http(Int)

    public var errorDescription: String? {
        switch self {
        case .needsKey: "Freesound needs a free API key: Settings → Sounds."
        case .badKey: "the API key wasn’t accepted. Check it in Settings → Sounds."
        case .busy(let seconds): "Too many searches for now; trying again is possible in \(seconds) s."
        case .http(let code): "The sound library answered with error \(code)."
        }
    }
}

// MARK: - Gentle queries

/// Turns a scene into a short search query and, when a query finds nothing, into shorter and
/// shorter ones: "A grey cat sleeps by the fireplace on a rainy night" → "cat fireplace night rain sleep",
/// then "cat fireplace night", "cat fireplace", "cat".
public enum GentleQuery {
    /// Words that never describe a sound.
    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "but", "of", "in", "on", "at", "to", "for", "with", "by", "from", "into",
        "is", "are", "was", "were", "be", "been", "it", "its", "this", "that", "these", "those", "there", "their",
        "his", "her", "he", "she", "they", "we", "you", "i", "my", "our", "your", "who", "what", "which", "as",
        "very", "just", "then", "than", "so", "not", "no", "one", "all", "some", "out", "up", "down", "over",
        "scene", "picture", "illustration", "image", "style", "show", "shows", "showing", "background", "soft",
        "light", "mood", "colors", "colours", "watercolor", "detailed", "beautiful", "little", "small", "big",
    ]

    /// The words that matter for a sound: nouns first (things that make noise), then verbs, as lemmas.
    public static func keywords(from text: String, limit: Int = 5) -> [String] {
        let cleaned = text.lowercased()
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        tagger.string = cleaned
        var nouns: [String] = []
        var verbs: [String] = []
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .omitOther, .joinNames]
        tagger.enumerateTags(in: cleaned.startIndex..<cleaned.endIndex, unit: .word, scheme: .lexicalClass,
                             options: options) { tag, range in
            let word = String(cleaned[range])
            let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue.lowercased()
            let base = (lemma?.isEmpty == false ? lemma! : word)
            guard base.count >= 3, !stopWords.contains(base), !stopWords.contains(word),
                  base.allSatisfy({ $0.isLetter || $0 == "-" }) else { return true }
            switch tag {
            case .noun?, .personalName?, .placeName?: if !nouns.contains(base) { nouns.append(base) }
            case .verb?: if !verbs.contains(base) { verbs.append(base) }
            default: break
            }
            return true
        }
        var words = nouns + verbs.filter { !nouns.contains($0) }
        if words.isEmpty {
            // The tagger doesn't know the language: keep the longer words as they are.
            words = cleaned.components(separatedBy: CharacterSet.letters.inverted)
                .filter { $0.count >= 4 && !stopWords.contains($0) }
            words = words.enumerated().filter { words.firstIndex(of: $0.element) == $0.offset }.map(\.element)
        }
        return Array(words.prefix(limit))
    }

    /// The text a scene's sound is looked for with: the English picture description when there is one
    /// (sound libraries are tagged in English), else an English translation, else the scene text.
    public static func sceneText(_ scene: StoryScene) -> String {
        let picture = scene.picturePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !picture.isEmpty { return picture }
        if let english = scene.translations["en"], !english.isEmpty { return english }
        return scene.text
    }

    /// A ready query for a scene: its keywords, joined.
    public static func suggestion(for scene: StoryScene) -> String {
        keywords(from: sceneText(scene), limit: 3).joined(separator: " ")
    }

    /// The query as typed (tidied), then shorter versions, at most `limit` in all.
    public static func attempts(for query: String, limit: Int = 4) -> [String] {
        let typed = query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(.whitespaces).inverted).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).map(String.init)
        guard !typed.isEmpty else { return [] }
        var attempts = [typed.prefix(6).joined(separator: " ")]
        var words = typed.count > 2 ? keywords(from: typed.joined(separator: " "), limit: 4) : typed
        if words.isEmpty { words = typed }
        for count in stride(from: min(words.count, 3), through: 1, by: -1) {
            let shorter = words.prefix(count).joined(separator: " ")
            if !attempts.contains(shorter) { attempts.append(shorter) }
        }
        return Array(attempts.prefix(limit))
    }
}

// MARK: - Search

/// What a search found, and what it had to give up.
public struct SoundSearchOutcome: Sendable {
    public var results: [SoundResult] = []
    /// The query that found them, when a shorter one had to be used.
    public var usedQuery: String?
    /// Problems per source (no key, too many searches), shown under the results.
    public var notes: [String] = []

    public init(results: [SoundResult] = [], usedQuery: String? = nil, notes: [String] = []) {
        self.results = results
        self.usedQuery = usedQuery
        self.notes = notes
    }
}

/// Searches Freesound and Openverse kindly: answers are remembered, a source that said "too many
/// requests" is left alone until it allows again, requests to one source are spaced out, and a query
/// that finds nothing is retried a few times with fewer words instead of failing.
public actor SoundSearch {
    private var cache: [String: [SoundResult]] = [:]
    private var blockedUntil: [SoundSource: Date] = [:]
    private var lastRequest: [SoundSource: Date] = [:]
    private let session: URLSession
    /// Requests to one source at most this often.
    private let spacing: TimeInterval = 1

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func search(_ query: String, kind: SoundKind, sources: [SoundSource],
                       freesoundKey: String?) async -> SoundSearchOutcome {
        var outcome = SoundSearchOutcome()
        let attempts = GentleQuery.attempts(for: query)
        guard !attempts.isEmpty else { return outcome }

        for source in sources {
            if source == .freesound, (freesoundKey ?? "").isEmpty {
                outcome.notes.append(SoundSearchError.needsKey.localizedDescription)
                continue
            }
            do {
                // Openverse allows few searches without a key: two tries at most there.
                for attempt in attempts.prefix(source == .openverse ? 2 : attempts.count) {
                    try Task.checkCancellation()
                    let found = try await results(for: attempt, kind: kind, source: source, key: freesoundKey)
                    if !found.isEmpty {
                        outcome.results += found
                        if attempt != attempts[0], outcome.usedQuery == nil { outcome.usedQuery = attempt }
                        break
                    }
                }
            } catch is CancellationError {
                return outcome
            } catch let error as URLError where error.code == .cancelled {
                return outcome
            } catch {
                outcome.notes.append("\(source.title): \(error.localizedDescription)")
            }
        }
        outcome.results = Self.merged(outcome.results)
        return outcome
    }

    /// Freesound first; the same sound found again through Openverse is dropped.
    static func merged(_ results: [SoundResult]) -> [SoundResult] {
        var seen: Set<String> = []
        return results.filter { result in
            let key = result.credit.title.lowercased() + "|" + result.credit.author.lowercased()
            return seen.insert(key).inserted
        }
    }

    private func results(for query: String, kind: SoundKind, source: SoundSource, key: String?) async throws -> [SoundResult] {
        let cacheKey = "\(source.rawValue)|\(kind.rawValue)|\(query)"
        if let cached = cache[cacheKey] { return cached }
        if let until = blockedUntil[source], until > Date() {
            throw SoundSearchError.busy(retryIn: Int(until.timeIntervalSinceNow.rounded(.up)))
        }
        if let last = lastRequest[source] {
            let wait = spacing - Date().timeIntervalSince(last)
            if wait > 0 { try await Task.sleep(for: .seconds(wait)) }
        }
        lastRequest[source] = Date()

        let request: URLRequest
        switch source {
        case .freesound: request = FreesoundAPI.request(query: query, kind: kind, key: key ?? "")
        case .openverse: request = OpenverseAPI.request(query: query, kind: kind)
        }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        switch status {
        case 200..<300: break
        case 401, 403: throw source == .freesound ? SoundSearchError.badKey : SoundSearchError.http(status)
        case 429:
            let retry = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 60
            blockedUntil[source] = Date().addingTimeInterval(min(max(retry, 10), 3600))
            throw SoundSearchError.busy(retryIn: Int(min(max(retry, 10), 3600)))
        default: throw SoundSearchError.http(status)
        }
        let found: [SoundResult]
        switch source {
        case .freesound: found = try FreesoundAPI.parse(data)
        case .openverse: found = try OpenverseAPI.parse(data, kind: kind)
        }
        cache[cacheKey] = found
        return found
    }
}

/// https://freesound.org/docs/api/ — `GET /apiv2/search/` with `Authorization: Token <key>`.
/// Checked against the Freesound source (MTG/freesound: apiv2/forms.py, serializers.py, settings.py).
public enum FreesoundAPI {
    static let fields = "id,name,username,license,duration,previews,url"

    public static func request(query: String, kind: SoundKind, key: String) -> URLRequest {
        // The search index keeps licence names; "Attribution" is CC BY, the others (NonCommercial,
        // Sampling+) are left out.
        var filter = #"license:("Attribution" OR "Creative Commons 0")"#
        filter += kind == .effect ? " duration:[0.3 TO 45]" : " duration:[15 TO 600] tag:music"
        var components = URLComponents(string: "https://freesound.org/apiv2/search/")!
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "filter", value: filter),
            URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "page_size", value: "30"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("Token \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    struct Page: Decodable {
        struct Sound: Decodable {
            let id: Int
            let name: String
            let username: String
            let license: String
            let duration: Double
            let previews: [String: String]
            let url: String?
        }
        let results: [Sound]
    }

    public static func parse(_ data: Data) throws -> [SoundResult] {
        try JSONDecoder().decode(Page.self, from: data).results.compactMap { sound in
            guard let license = SoundLicense(deedURL: sound.license),
                  let preview = (sound.previews["preview-hq-mp3"] ?? sound.previews["preview-lq-mp3"]).flatMap(URL.init)
            else { return nil }
            let title = (sound.name as NSString).deletingPathExtension
            return SoundResult(id: "freesound:\(sound.id)", source: .freesound, duration: sound.duration,
                               audioURL: preview, fileExtension: "mp3",
                               credit: SoundCredit(title: title, author: sound.username, source: "Freesound",
                                                   pageURL: sound.url.flatMap(URL.init), license: license))
        }
    }
}

/// https://api.openverse.org/v1/#tag/audio — `GET /v1/audio/`, no key needed.
/// Checked against the Openverse source (WordPress/openverse: api/api/serializers, constants).
public enum OpenverseAPI {
    /// Formats AVFoundation plays.
    static let playable: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf"]

    public static func request(query: String, kind: SoundKind) -> URLRequest {
        var components = URLComponents(string: "https://api.openverse.org/v1/audio/")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "license", value: "cc0,pdm,by"),
            URLQueryItem(name: "category", value: kind == .effect ? "sound_effect" : "music"),
            URLQueryItem(name: "page_size", value: "20"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 20)
        request.setValue("StoryStudio/0.1 (macOS; https://github.com/agisight/story-studio)", forHTTPHeaderField: "User-Agent")
        return request
    }

    struct Page: Decodable {
        struct Audio: Decodable {
            let id: String
            let title: String?
            let url: String?
            let creator: String?
            let license: String
            let license_version: String?
            let license_url: String?
            let foreign_landing_url: String?
            let source: String?
            let duration: Int?
            let filetype: String?
        }
        let results: [Audio]
    }

    public static func parse(_ data: Data, kind: SoundKind) throws -> [SoundResult] {
        try JSONDecoder().decode(Page.self, from: data).results.compactMap { audio in
            let code = audio.license.lowercased()
            guard SoundLicense.allowedCodes.contains(code), let url = audio.url.flatMap(URL.init) else { return nil }
            let type = (audio.filetype ?? url.pathExtension).lowercased()
            guard playable.contains(type) else { return nil }
            let license = SoundLicense(code: code, version: audio.license_version,
                                       url: audio.license_url.flatMap(URL.init))
            let source = audio.source.map(Self.sourceName) ?? "Openverse"
            return SoundResult(id: "openverse:\(audio.id)", source: .openverse,
                               duration: Double(audio.duration ?? 0) / 1000, audioURL: url, fileExtension: type,
                               credit: SoundCredit(title: audio.title ?? "Untitled", author: audio.creator ?? "",
                                                   source: source, pageURL: audio.foreign_landing_url.flatMap(URL.init),
                                                   license: license))
        }
    }

    /// "wikimedia_audio" → "Wikimedia Commons", "jamendo" → "Jamendo".
    static func sourceName(_ code: String) -> String {
        switch code {
        case "wikimedia_audio": "Wikimedia Commons"
        case "freesound": "Freesound"
        case "jamendo": "Jamendo"
        case "ccmixter": "ccMixter"
        default: code.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}

// MARK: - Download

public enum SoundDownloader {
    /// Saves the sound into `<story>/Sounds/` (once; the same sound is reused) and makes a scene sound of it.
    public static func download(_ result: SoundResult, into folder: URL, kind: SoundKind,
                                session: URLSession = .shared) async throws -> SceneSound {
        let sounds = folder.appendingPathComponent("Sounds", isDirectory: true)
        try FileManager.default.createDirectory(at: sounds, withIntermediateDirectories: true)
        let name = result.id.replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-")).inverted).joined()
        let file = sounds.appendingPathComponent("\(name).\(result.fileExtension)")
        if !FileManager.default.fileExists(atPath: file.path) {
            let (temporary, response) = try await session.download(from: result.audioURL)
            if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
                try? FileManager.default.removeItem(at: temporary)
                throw SoundSearchError.http(status)
            }
            try FileManager.default.moveItem(at: temporary, to: file)
        }
        var duration = result.duration
        if let loaded = try? await AVURLAsset(url: file).load(.duration).seconds, loaded.isFinite, loaded > 0 {
            duration = loaded
        }
        return SceneSound(fileURL: file, duration: duration, volume: kind == .music ? 0.35 : 0.8,
                          loops: kind == .music, credit: result.credit)
    }
}
