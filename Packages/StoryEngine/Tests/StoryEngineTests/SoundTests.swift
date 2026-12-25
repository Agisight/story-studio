import AVFoundation
import XCTest
@testable import StoryEngine

final class SoundTests: XCTestCase {
    func testLicenseFromDeedURL() {
        XCTAssertEqual(SoundLicense(deedURL: "http://creativecommons.org/publicdomain/zero/1.0/")?.code, "cc0")
        let by = SoundLicense(deedURL: "https://creativecommons.org/licenses/by/4.0/")
        XCTAssertEqual(by?.code, "by")
        XCTAssertEqual(by?.version, "4.0")
        XCTAssertEqual(by?.name, "CC BY 4.0")
        XCTAssertTrue(by?.needsAttribution ?? false)
        XCTAssertNil(SoundLicense(deedURL: "https://creativecommons.org/licenses/by-nc/4.0/"))
        XCTAssertNil(SoundLicense(deedURL: "http://creativecommons.org/licenses/sampling+/1.0/"))
    }

    func testFreesoundKeepsOnlyFreeLicences() throws {
        let json = """
            {"count": 3, "next": null, "previous": null, "results": [
              {"id": 1, "name": "rain.wav", "username": "ann", "duration": 4.5,
               "license": "http://creativecommons.org/publicdomain/zero/1.0/",
               "url": "https://freesound.org/people/ann/sounds/1/",
               "previews": {"preview-hq-mp3": "https://cdn.freesound.org/previews/0/1_1-hq.mp3"}},
              {"id": 2, "name": "door", "username": "bob", "duration": 1.2,
               "license": "https://creativecommons.org/licenses/by/4.0/",
               "previews": {"preview-lq-mp3": "https://cdn.freesound.org/previews/0/2_2-lq.mp3"}},
              {"id": 3, "name": "nc", "username": "cy", "duration": 2,
               "license": "https://creativecommons.org/licenses/by-nc/4.0/",
               "previews": {"preview-hq-mp3": "https://cdn.freesound.org/previews/0/3_3-hq.mp3"}}
            ]}
            """
        let results = try FreesoundAPI.parse(Data(json.utf8))
        XCTAssertEqual(results.map(\.id), ["freesound:1", "freesound:2"])
        XCTAssertEqual(results[0].credit.title, "rain")
        XCTAssertEqual(results[1].credit.license.code, "by")
        XCTAssertTrue(results[1].credit.line.contains("by bob"))
    }

    func testFreesoundRequestFiltersLicences() throws {
        let request = FreesoundAPI.request(query: "rain", kind: .effect, key: "KEY")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Token KEY")
        let items = URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        let filter = try XCTUnwrap(items.first { $0.name == "filter" }?.value)
        XCTAssertTrue(filter.contains(#""Attribution" OR "Creative Commons 0""#))
    }

    func testOpenverseSkipsUnplayableAndNonFree() throws {
        let json = """
            {"result_count": 3, "results": [
              {"id": "a1", "title": "Birds", "url": "https://example.org/birds.mp3", "creator": "Dee",
               "license": "by", "license_version": "3.0", "license_url": "https://creativecommons.org/licenses/by/3.0/",
               "foreign_landing_url": "https://commons.wikimedia.org/wiki/File:Birds.mp3",
               "source": "wikimedia_audio", "duration": 12500, "filetype": "mp3"},
              {"id": "a2", "title": "Ogg", "url": "https://example.org/x.ogg", "license": "cc0", "filetype": "ogg"},
              {"id": "a3", "title": "NC", "url": "https://example.org/y.mp3", "license": "by-nc", "filetype": "mp3"}
            ]}
            """
        let results = try OpenverseAPI.parse(Data(json.utf8), kind: .effect)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].duration, 12.5, accuracy: 0.001)
        XCTAssertEqual(results[0].credit.source, "Wikimedia Commons")
        XCTAssertEqual(results[0].credit.license.name, "CC BY 3.0")
    }

    func testGentleQueryGetsShorter() {
        let attempts = GentleQuery.attempts(for: "Heavy rain on the old window!")
        XCTAssertEqual(attempts.first, "heavy rain on the old window")
        XCTAssertLessThanOrEqual(attempts.count, 4)
        XCTAssertEqual(attempts.last?.split(separator: " ").count, 1)
        XCTAssertEqual(GentleQuery.attempts(for: "rain"), ["rain"])
        XCTAssertEqual(GentleQuery.attempts(for: "  "), [])

        let words = GentleQuery.keywords(from: "A grey cat sleeps by the fireplace")
        XCTAssertTrue(words.contains("cat"), "\(words)")
        XCTAssertTrue(words.contains("fireplace"), "\(words)")
        XCTAssertFalse(words.contains("the"))
    }

    func testEnvelopeFadesAndDucks() {
        let plain = SoundtrackMixer.envelope(start: 2, end: 6, volume: 0.8, fadeIn: 0.5, fadeOut: 1)
        XCTAssertEqual(plain.first?.volume, 0)
        XCTAssertEqual(plain.last?.volume, 0)
        XCTAssertEqual(plain.map(\.time), [2, 2.5, 5, 6])
        XCTAssertEqual(plain[1].volume, 0.8, accuracy: 0.0001)

        // Fades longer than the sound are shrunk to fit.
        let short = SoundtrackMixer.envelope(start: 0, end: 1, volume: 1, fadeIn: 1, fadeOut: 1)
        XCTAssertEqual(short.map(\.time), [0, 0.5, 1])

        let music = SoundtrackMixer.envelope(start: 0, end: 20, volume: 0.5, fadeIn: 1, fadeOut: 2,
                                             speech: [5...8, 8.5...10], duck: 0.4)
        XCTAssertEqual(music.first { $0.time == 5 }?.volume ?? 0, 0.2, accuracy: 0.0001)
        XCTAssertEqual(music.first { $0.time == 10 }?.volume ?? 0, 0.2, accuracy: 0.0001)
        // The two sentences are close: the music stays down between them.
        XCTAssertFalse(music.contains { $0.time > 8 && $0.time < 8.5 && $0.volume > 0.21 })
        XCTAssertTrue(music.contains { $0.time > 10 && $0.volume == 0.5 })
        XCTAssertEqual(SoundtrackMixer.mergedDips([5...8, 8.5...10]), [5...10])
    }

    func testSoundsSurviveManifestAndReachTheVideo() async throws {
        let folder = try TestStory.makeFolder(texts: ["A door opens.", "Rain falls."])
        defer { try? FileManager.default.removeItem(at: folder) }
        let tone = folder.appendingPathComponent("Sounds/tone.wav")
        try FileManager.default.createDirectory(at: tone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.writeTone(to: tone, seconds: 1.5)

        let credit = SoundCredit(title: "Tone", author: "Tester", source: "Freesound",
                                 pageURL: URL(string: "https://freesound.org/s/1/"),
                                 license: SoundLicense(code: "by", version: "4.0",
                                                       url: URL(string: "https://creativecommons.org/licenses/by/4.0/")))
        var project = try StoryLoader.load(folder: folder)
        project.scenes[1].sounds = [SceneSound(fileURL: tone, duration: 1.5, volume: 0.7, loops: true, credit: credit)]
        project.music = SceneSound(fileURL: tone, duration: 1.5, volume: 0.3, loops: true, credit: credit)
        try StoryLoader.saveManifest(project)

        let reloaded = try StoryLoader.load(folder: folder)
        XCTAssertEqual(reloaded.scenes[1].sounds.first?.volume, 0.7)
        XCTAssertEqual(reloaded.scenes[1].sounds.first?.loops, true)
        XCTAssertEqual(reloaded.scenes[1].sounds.first?.credit, credit)
        XCTAssertEqual(reloaded.music?.fileURL.standardizedFileURL, tone.standardizedFileURL)

        var settings = RenderSettings()
        settings.fps = 10
        let prepared = try await StoryRenderer.prepare(reloaded)
        let results = try await StoryRenderer.export(project: reloaded, prepared: prepared, formats: [.landscape16x9],
                                                     outputFolder: folder.appendingPathComponent("Export"),
                                                     settings: settings)
        let asset = AVURLAsset(url: results[0].videoURL)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let video = try await asset.load(.duration).seconds
        XCTAssertEqual(video, Timeline(project: reloaded, settings: settings).duration, accuracy: 0.3)

        let credits = try String(contentsOf: try XCTUnwrap(results[0].creditsURL), encoding: .utf8)
        XCTAssertTrue(credits.contains("“Tone” by Tester"))
        XCTAssertEqual(credits.components(separatedBy: "“Tone”").count, 2, "the same sound is credited once")
    }

    func testGeneratedSoundIsSavedAndCredited() throws {
        let folder = try TestStory.makeFolder(texts: ["Rain falls."])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = GeneratedSound.fileURL(in: folder, prompt: "Rain on a tin roof!", date: Date(timeIntervalSince1970: 7))
        XCTAssertEqual(file.lastPathComponent, "made-rain-on-a-tin-roof-7.wav")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)

        // Two seconds of stereo: a tone on the left, silence on the right, as the model hands it over.
        let rate = 44_100.0
        var samples: [Float] = []
        for i in 0..<Int(rate * 2) {
            samples += [Float(sin(2 * Double.pi * 440 * Double(i) / rate) * 0.5), 0]
        }
        try GeneratedSound.writeWAV(interleaved: samples, channels: 2, sampleRate: rate, to: file)
        let written = try AVAudioFile(forReading: file)
        XCTAssertEqual(written.fileFormat.channelCount, 2)
        XCTAssertEqual(Double(written.length) / rate, 2, accuracy: 0.01)
        XCTAssertThrowsError(try GeneratedSound.writeWAV(interleaved: [], channels: 2, sampleRate: rate, to: file))

        let sound = GeneratedSound.sceneSound(file: file, prompt: " Rain on a tin roof ", duration: 10, kind: .effect)
        XCTAssertEqual(sound.credit.title, "Rain on a tin roof")
        XCTAssertTrue(sound.loops, "a long effect fills the scene")
        XCTAssertFalse(GeneratedSound.sceneSound(file: file, prompt: "bark", duration: 3, kind: .effect).loops)
        XCTAssertEqual(sound.credit.license.badge, "AI")
        XCTAssertFalse(sound.credit.license.needsAttribution)

        var project = try StoryLoader.load(folder: folder)
        project.scenes[0].sounds = [sound]
        try StoryLoader.saveManifest(project)
        let reloaded = try StoryLoader.load(folder: folder)
        XCTAssertEqual(reloaded.scenes[0].sounds.first?.credit, sound.credit)
        let credits = try XCTUnwrap(SoundCredits.text(for: reloaded))
        XCTAssertTrue(credits.contains("Stable Audio 3"))
        XCTAssertTrue(credits.contains("Stability AI Community License"))
    }

    func testLyriaRequestAndAnswer() throws {
        let request = try LyriaMusic(apiKey: "KEY", model: .song).request(prompt: "Calm piano for a fairy tale")
        XCTAssertEqual(request.url?.absoluteString, "https://generativelanguage.googleapis.com/v1beta/interactions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-goog-api-key"), "KEY")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body["model"], "lyria-3.5")
        XCTAssertEqual(body["input"], "Calm piano for a fairy tale. Instrumental only, no vocals.")
        XCTAssertEqual(LyriaMusic.prompt(from: "A folk song with vocals"), "A folk song with vocals")
        XCTAssertEqual(LyriaMusic.Model.clip.priceText, "$0.04")

        let mp3 = Data([0x49, 0x44, 0x33, 0x04, 0x00]).base64EncodedString()
        let answer = """
            {"id": "x", "steps": [
              {"type": "user_input", "content": [{"type": "text", "text": "prompt"}]},
              {"type": "model_output", "content": [
                {"type": "text", "text": "[Intro] soft piano"},
                {"type": "audio", "data": "\(mp3)"}]}]}
            """
        let audio = try LyriaMusic.audio(in: Data(answer.utf8))
        XCTAssertEqual(audio.fileExtension, "mp3")
        XCTAssertEqual(audio.data.count, 5)
        XCTAssertEqual(LyriaMusic.fileExtension(of: Data("RIFF....".utf8), mimeType: nil), "wav")

        let refused = #"{"steps": [{"type": "model_output", "content": [{"type": "text", "text": "Blocked"}]}]}"#
        XCTAssertThrowsError(try LyriaMusic.audio(in: Data(refused.utf8))) { error in
            XCTAssertTrue(error.localizedDescription.contains("Blocked"))
        }
        XCTAssertEqual(SoundLicense.lyria.badge, "AI")
        XCTAssertTrue(SoundLicense.lyria.isGenerated)
    }

    /// A 440 Hz sine wave as a 16-bit WAV.
    static func writeTone(to url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let frames = AVAudioFrameCount(seconds * 44_100)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        let samples = buffer.floatChannelData![0]
        for i in 0..<Int(frames) {
            samples[i] = Float(sin(2 * Double.pi * 440 * Double(i) / 44_100) * 0.5)
        }
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
        ])
        try file.write(from: buffer)
    }
}
