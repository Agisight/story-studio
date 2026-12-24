import AVFoundation
import CoreImage

/// Renders frames with Core Image straight into an H.264 MP4 via AVAssetWriter.
public final class VideoExporter {
    private let context: CIContext
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709)!

    public init(context: CIContext = CIContext(options: [.cacheIntermediates: false])) {
        self.context = context
    }

    public func export(_ composer: FrameComposer, fps: Int, bitRate: Int, to url: URL,
                       progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }

        let size = composer.format.size
        let width = Int(size.width)
        let height = Int(size.height)

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let outputSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: outputSettings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])

        guard writer.canAdd(input) else { throw StoryError.export("can't add a video track") }
        writer.add(input)
        guard writer.startWriting() else {
            throw StoryError.export(writer.error?.localizedDescription ?? "can't start writing")
        }
        writer.startSession(atSourceTime: .zero)

        let frameCount = max(1, Int((composer.timeline.duration * Double(fps)).rounded()))
        let bounds = CGRect(origin: .zero, size: size)

        do {
            for frame in 0..<frameCount {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    if writer.status == .failed { throw StoryError.export(writer.error?.localizedDescription ?? "writer failed") }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                guard let pool = adaptor.pixelBufferPool else { throw StoryError.export("no pixel buffer pool") }

                let appended = try autoreleasepool { () throws -> Bool in
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    guard let buffer else { throw StoryError.export("can't allocate a frame") }
                    let image = composer.image(at: Double(frame) / Double(fps))
                    context.render(image, to: buffer, bounds: bounds, colorSpace: colorSpace)
                    return adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame),
                                                                                timescale: CMTimeScale(fps)))
                }
                guard appended else {
                    throw StoryError.export(writer.error?.localizedDescription ?? "can't append frame \(frame)")
                }
                progress?(Double(frame + 1) / Double(frameCount))
            }
        } catch {
            writer.cancelWriting()
            try? fm.removeItem(at: url)
            throw error
        }

        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(frameCount), timescale: CMTimeScale(fps)))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw StoryError.export(writer.error?.localizedDescription ?? "can't finish the file")
        }
    }
}
