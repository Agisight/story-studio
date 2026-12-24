import CoreImage
import CoreVideo
import Vision

/// The cut-out main subject of a picture, for the "living picture" effect.
public struct SubjectLayer: @unchecked Sendable {
    /// Soft-edged mask at the picture's size: white = subject.
    public let mask: CIImage
    /// Subject bounds, normalized, origin at bottom-left.
    public let bounds: CGRect
}

public enum SubjectMasker {
    /// Separates all foreground objects Vision finds (people, animals, things) from the background.
    /// Returns `nil` when there is no clear subject or it fills almost the whole picture.
    public static func subject(in image: CGImage) -> SubjectLayer? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let result = request.results?.first,
              !result.allInstances.isEmpty,
              let buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler),
              let bounds = maskBounds(buffer)
        else { return nil }

        // A "subject" that covers the whole picture would just move the whole picture.
        guard bounds.width * bounds.height < 0.8 else { return nil }
        // The buffer has one (red) channel; spread it to gray so every mask filter reads it the same way.
        let raw = CIImage(cvPixelBuffer: buffer).applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputBVector": CIVector(x: 1, y: 0, z: 0, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        ])
        let mask = raw.clampedToExtent().applyingGaussianBlur(sigma: 1.5).cropped(to: raw.extent)
        return SubjectLayer(mask: mask, bounds: bounds)
    }

    /// Bounding box of mask values above 0.5, normalized with origin at bottom-left.
    static func maskBounds(_ buffer: CVPixelBuffer) -> CGRect? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float,
              let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var minX = width, minY = height, maxX = -1, maxY = -1
        let step = 4
        for y in stride(from: 0, to: height, by: step) {
            let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float32.self)
            for x in stride(from: 0, to: width, by: step) where row[x] > 0.5 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let w = Double(width), h = Double(height)
        // Rows go top to bottom; flip to bottom-left origin.
        return CGRect(x: Double(minX) / w, y: 1 - Double(maxY + step) / h,
                      width: Double(maxX - minX + step) / w, height: Double(maxY - minY + step) / h)
    }
}
