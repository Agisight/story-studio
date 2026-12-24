import AVFoundation
import CoreImage

/// A generated clip opened for reading; loading uses the async AVFoundation APIs.
public struct PreparedClip: @unchecked Sendable {
    public let url: URL
    public let duration: Double
    public let size: CGSize
    let asset: AVURLAsset
    let track: AVAssetTrack

    public static func load(_ url: URL) async throws -> PreparedClip {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw StoryError.export("\(url.lastPathComponent) has no video track")
        }
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        return PreparedClip(url: url, duration: duration, size: size, asset: asset, track: track)
    }
}

/// Frame-accurate access to a clip. Reads forward with AVAssetReader (fast for export, which asks for
/// frames in order) and reopens the reader when asked for an earlier time (preview scrubbing).
final class ClipFrames {
    let clip: PreparedClip
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var current: (time: Double, image: CIImage)?
    private var upcoming: (time: Double, image: CIImage)?

    init(clip: PreparedClip) {
        self.clip = clip
    }

    var size: CGSize { clip.size }

    func image(at time: Double) -> CIImage {
        let t = min(max(time, 0), max(clip.duration - 0.001, 0))
        if let current, t < current.time - 0.0005 {
            open(at: t)
        } else if reader == nil, current == nil {
            open(at: t)
        }

        while let next = nextFrame(), next.time <= t + 0.0005 {
            current = next
            upcoming = nil
        }
        // Before the first decoded frame of a fresh reader, show that frame.
        if current == nil, let upcoming { current = upcoming }
        return current?.image ?? CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size))
    }

    private func open(at time: Double) {
        reader?.cancelReading()
        current = nil
        upcoming = nil
        guard let reader = try? AVAssetReader(asset: clip.asset) else { return }
        let output = AVAssetReaderTrackOutput(track: clip.track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return }
        reader.add(output)
        let start = CMTime(seconds: max(time - 0.05, 0), preferredTimescale: 600)
        reader.timeRange = CMTimeRange(start: start, end: .positiveInfinity)
        guard reader.startReading() else { return }
        self.reader = reader
        self.output = output
    }

    /// Peeks the next decoded frame without consuming it from `upcoming`.
    private func nextFrame() -> (time: Double, image: CIImage)? {
        if let upcoming { return upcoming }
        guard let output, let sample = output.copyNextSampleBuffer(),
              let buffer = CMSampleBufferGetImageBuffer(sample) else { return nil }
        let frame = (time: CMSampleBufferGetPresentationTimeStamp(sample).seconds, image: CIImage(cvPixelBuffer: buffer))
        upcoming = frame
        return frame
    }
}
