import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Motion without AI: the cut-out subject sits a little in front of the background and
/// moves on its own (slow push towards the viewer, breathing, a slight sway) while a soft
/// light glint passes over it. The original subject stays in the background, so the cut-out
/// always covers it and no hole appears. A picture with no separate subject (a slide, a
/// landscape) breathes and sways as a whole under the same glint, so its text stays sharp.
enum LivingPicture {
    /// For pictures where Vision finds no subject: the whole frame moves gently and the light passes over it.
    static func composeWhole(background: CIImage, canvas: CGRect, time: Double) -> CIImage {
        let breathing = 0.006 * sin(2 * .pi * time / 3.2)
        let scale = 1 + breathing
        let sway = canvas.width * 0.002 * sin(2 * .pi * time / 5.5)
        let lift = canvas.height * 0.003 * sin(2 * .pi * time / 4.1 + 1)
        let center = CGPoint(x: canvas.midX, y: canvas.midY)
        let motion = CGAffineTransform(translationX: -center.x, y: -center.y)
            .concatenating(CGAffineTransform(scaleX: scale + 0.012, y: scale + 0.012))
            .concatenating(CGAffineTransform(translationX: center.x + sway, y: center.y + lift))
        // Slightly enlarged so the sway never shows an edge.
        var frame = background.clampedToExtent().transformed(by: motion).cropped(to: canvas)
        if let glint = glint(mask: nil, canvas: canvas, time: time) {
            frame = glint.composited(over: frame)
        }
        return frame.cropped(to: canvas)
    }

    static func compose(background: CIImage, source: CIImage, subject: SubjectLayer, sourceSize: CGSize,
                        camera: CGAffineTransform, canvas: CGRect, time: Double, progress: Double) -> CIImage {
        let p = Easing.smooth(min(max(progress, 0), 1))
        // Subject anchor: the middle of its bottom edge, so it grows "towards" the viewer from the ground.
        let anchor = CGPoint(x: subject.bounds.midX * sourceSize.width,
                             y: subject.bounds.minY * sourceSize.height).applying(camera)

        let breathing = 0.008 * sin(2 * .pi * time / 3.2)
        let scale = 1 + 0.035 * p + breathing
        let sway = canvas.width * 0.003 * sin(2 * .pi * time / 5.5)
        let lift = canvas.height * 0.004 * sin(2 * .pi * time / 4.1 + 1)

        let parallax = CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: anchor.x + sway, y: anchor.y + lift))
        let total = camera.concatenating(parallax)

        let mask = subject.mask.transformed(by: total)
        let cutout = source.transformed(by: total)
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask,
            ])

        // A soft shadow under the cut-out separates it from the background.
        let shadow = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35)).cropped(to: canvas)
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey: CIImage.empty(),
                kCIInputMaskImageKey: mask.transformed(by: CGAffineTransform(translationX: 0, y: -canvas.height * 0.006))
                    .clampedToExtent().applyingGaussianBlur(sigma: canvas.height * 0.01).cropped(to: canvas),
            ])

        var frame = shadow.composited(over: background)
        frame = cutout.composited(over: frame)
        if let glint = glint(mask: mask, canvas: canvas, time: time) {
            frame = glint.composited(over: frame)
        }
        return frame.cropped(to: canvas)
    }

    /// A diagonal band of light that crosses the subject every few seconds.
    private static func glint(mask: CIImage?, canvas: CGRect, time: Double) -> CIImage? {
        let period = 4.5
        let phase = (time.truncatingRemainder(dividingBy: period)) / period
        guard phase < 0.5 else { return nil }
        let travel = canvas.width + canvas.height
        let x = -canvas.height + travel * phase * 2
        let gradient = CIFilter.smoothLinearGradient()
        gradient.point0 = CGPoint(x: x, y: 0)
        gradient.point1 = CGPoint(x: x + canvas.width * 0.12, y: canvas.height * 0.12)
        gradient.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 0)
        gradient.color1 = CIColor(red: 1, green: 0.97, blue: 0.9, alpha: 0.22)
        guard let band = gradient.outputImage?.cropped(to: canvas) else { return nil }
        // Fade the band out again on its far side.
        let fade = CIFilter.smoothLinearGradient()
        fade.point0 = CGPoint(x: x + canvas.width * 0.12, y: canvas.height * 0.12)
        fade.point1 = CGPoint(x: x + canvas.width * 0.24, y: canvas.height * 0.24)
        fade.color0 = CIColor(red: 1, green: 1, blue: 1, alpha: 1)
        fade.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let falloff = fade.outputImage?.cropped(to: canvas) else { return nil }
        let shaped = band.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: falloff,
        ])
        guard let mask else { return shaped }
        return shaped.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask,
        ])
    }
}
