import AVFoundation
import Foundation

/// Mixes the whole soundtrack of one video into an AAC file: the narration, every scene's sounds
/// (each starts with its scene, plays once or loops, fades out when the scene ends) and the story music
/// (loops, fades in and out, and gets quieter while the narrator speaks).
public enum SoundtrackMixer {
    /// Volume at a moment; between points the volume changes in a straight line.
    public struct Point: Equatable, Sendable {
        public let time: Double
        public let volume: Double
    }

    /// How loud the music stays under the voice.
    public static let duckLevel = 0.4

    /// Writes the soundtrack to `output` (.m4a). Returns false, writing nothing, when there is nothing to hear.
    public static func render(project: StoryProject, timeline: Timeline, narration: [(url: URL, start: Double)],
                              to output: URL) async throws -> Bool {
        let composition = AVMutableComposition()
        var parameters: [AVMutableAudioMixInputParameters] = []
        let end = timeline.duration

        // Narration: one track, clips one after another.
        var speech: [ClosedRange<Double>] = []
        if !narration.isEmpty, let voice = composition.addMutableTrack(withMediaType: .audio,
                                                                       preferredTrackID: kCMPersistentTrackID_Invalid) {
            var voiceEnd = 0.0
            for clip in narration {
                let asset = AVURLAsset(url: clip.url)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else { continue }
                // Inserting before the current end would push later clips back, so a late clip waits its turn.
                let start = max(clip.start, voiceEnd)
                guard start < end else { continue }
                let length = min(try await asset.load(.duration).seconds, end - start)
                guard length > 0.02 else { continue }
                try voice.insertTimeRange(CMTimeRange(start: .zero, duration: time(length)), of: track, at: time(start))
                voiceEnd = start + length
                speech.append(start...voiceEnd)
            }
            if speech.isEmpty { composition.removeTrack(voice) }
        }

        // Scene sounds: each on its own track, so they may overlap across transitions.
        for (index, scene) in project.scenes.enumerated() where index < timeline.scenes.count {
            let window = timeline.scenes[index]
            for sound in scene.sounds {
                let start = window.start + max(sound.delay, 0)
                guard let placed = try await insert(sound, into: composition, from: start,
                                                    until: min(window.end, end)) else { continue }
                let (track, soundEnd) = (placed.track, placed.end)
                // Sounds that are cut off by the scene's end fade out; ones that end by themselves just end.
                let cut = sound.loops || soundEnd < start + sound.duration - 0.05
                let input = AVMutableAudioMixInputParameters(track: track)
                apply(envelope(start: start, end: soundEnd, volume: sound.volume, fadeIn: 0.05,
                               fadeOut: cut ? min(0.8, window.duration / 4) : 0.05), to: input)
                parameters.append(input)
            }
        }

        // Story music under everything.
        if let music = project.music,
           let placed = try await insert(music, into: composition, from: 0, until: end, loops: true) {
            let input = AVMutableAudioMixInputParameters(track: placed.track)
            apply(envelope(start: 0, end: placed.end, volume: music.volume, fadeIn: 1.0, fadeOut: 2.0,
                           speech: speech, duck: duckLevel), to: input)
            parameters.append(input)
        }

        guard !composition.tracks.isEmpty else { return false }
        let mix = AVMutableAudioMix()
        mix.inputParameters = parameters

        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw StoryError.export("can't mix the sounds")
        }
        session.audioMix = mix
        try await session.export(to: output, as: .m4a)
        return true
    }

    /// Puts `sound` on a new track from `start`, once or repeated, but never past `limit`.
    /// Returns the track and where the sound ends.
    private static func insert(_ sound: SceneSound, into composition: AVMutableComposition, from start: Double,
                               until limit: Double, loops: Bool? = nil) async throws -> (track: AVMutableCompositionTrack, end: Double)? {
        guard start < limit - 0.05 else { return nil }
        let asset = AVURLAsset(url: sound.fileURL)
        guard let source = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let length = try await asset.load(.duration).seconds
        guard length.isFinite, length > 0.05,
              let track = composition.addMutableTrack(withMediaType: .audio,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid)
        else { return nil }
        var cursor = start
        repeat {
            let piece = min(length, limit - cursor)
            guard piece > 0.05 else { break }
            try track.insertTimeRange(CMTimeRange(start: .zero, duration: time(piece)), of: source, at: time(cursor))
            cursor += piece
        } while (loops ?? sound.loops) && cursor < limit - 0.05
        return (track: track, end: cursor)
    }

    private static func time(_ seconds: Double) -> CMTime {
        CMTime(seconds: seconds, preferredTimescale: 44_100)
    }

    /// Volume points for a sound between `start` and `end`: fade in, hold `volume`, fade out, and dip to
    /// `duck` × volume around every stretch of `speech`.
    public static func envelope(start: Double, end: Double, volume: Double, fadeIn: Double, fadeOut: Double,
                                speech: [ClosedRange<Double>] = [], duck: Double = 1) -> [Point] {
        guard end > start else { return [] }
        // Fades never take more than the whole sound.
        let scale = min(1, (end - start) / max(fadeIn + fadeOut, 0.0001))
        let fadeIn = max(fadeIn * scale, 0)
        let fadeOut = max(fadeOut * scale, 0)
        let dips = mergedDips(speech)

        func fade(_ t: Double) -> Double {
            var value = 1.0
            if fadeIn > 0, t < start + fadeIn { value = min(value, (t - start) / fadeIn) }
            if fadeOut > 0, t > end - fadeOut { value = min(value, (end - t) / fadeOut) }
            return min(max(value, 0), 1)
        }
        func dip(_ t: Double) -> Double {
            var value = 1.0
            for range in dips {
                let level: Double
                if t <= range.lowerBound - dipDown || t >= range.upperBound + dipUp {
                    level = 1
                } else if t < range.lowerBound {
                    level = 1 - (1 - duck) * (t - (range.lowerBound - dipDown)) / dipDown
                } else if t <= range.upperBound {
                    level = duck
                } else {
                    level = duck + (1 - duck) * (t - range.upperBound) / dipUp
                }
                value = min(value, level)
            }
            return value
        }

        var times: Set<Double> = [start, start + fadeIn, end - fadeOut, end]
        if duck < 1 {
            for range in dips {
                times.formUnion([range.lowerBound - dipDown, range.lowerBound, range.upperBound, range.upperBound + dipUp])
            }
        }
        return times.filter { $0 >= start && $0 <= end }.sorted().map { t in
            Point(time: t, volume: volume * fade(t) * (duck < 1 ? dip(t) : 1))
        }
    }

    private static let dipDown = 0.3
    private static let dipUp = 0.5

    /// Speech stretches whose dips would touch are joined, so the music doesn't bob up between sentences.
    static func mergedDips(_ speech: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        var merged: [ClosedRange<Double>] = []
        for range in speech.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = merged.last, range.lowerBound - dipDown <= last.upperBound + dipUp {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func apply(_ points: [Point], to input: AVMutableAudioMixInputParameters) {
        guard let first = points.first else { return }
        input.setVolume(Float(first.volume), at: time(first.time))
        for (a, b) in zip(points, points.dropFirst()) where b.time > a.time && a.volume != b.volume {
            input.setVolumeRamp(fromStartVolume: Float(a.volume), toEndVolume: Float(b.volume),
                                timeRange: CMTimeRange(start: time(a.time), duration: time(b.time - a.time)))
        }
    }
}
