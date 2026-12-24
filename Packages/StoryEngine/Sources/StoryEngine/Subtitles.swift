import CoreGraphics
import CoreImage
import CoreText
import Foundation
import NaturalLanguage

public enum SubtitleSplitter {
    /// About two lines of subtitles.
    public static let maxCharacters = 84

    /// Splits scene text into subtitle cues: by sentence (NLTokenizer, works for any language),
    /// long sentences by words, short neighbours merged back together.
    public static func chunks(from text: String, maxCharacters: Int = maxCharacters) -> [String] {
        let clean = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty else { return [] }

        var sentences: [String] = []
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = clean
        tokenizer.enumerateTokens(in: clean.startIndex..<clean.endIndex) { range, _ in
            let sentence = clean[range].trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty { sentences.append(sentence) }
            return true
        }
        if sentences.isEmpty { sentences = [clean] }

        var pieces: [String] = []
        for sentence in sentences {
            if sentence.count <= maxCharacters {
                pieces.append(sentence)
            } else {
                let parts = (Double(sentence.count) / Double(maxCharacters)).rounded(.up)
                let target = min(maxCharacters, Int((Double(sentence.count) / parts).rounded(.up)) + 8)
                pieces += wrap(sentence, limit: target)
            }
        }

        var result: [String] = []
        for piece in pieces {
            if let last = result.last, last.count + 1 + piece.count <= maxCharacters {
                result[result.count - 1] = last + " " + piece
            } else {
                result.append(piece)
            }
        }
        return result
    }

    static func wrap(_ text: String, limit: Int) -> [String] {
        var lines: [String] = []
        var line = ""
        for word in text.split(separator: " ") {
            if line.isEmpty {
                line = String(word)
            } else if line.count + 1 + word.count <= limit {
                line += " " + word
            } else {
                lines.append(line)
                line = String(word)
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}

public enum SRTWriter {
    public static func string(for cues: [SubtitleCue]) -> String {
        cues.enumerated().map { index, cue in
            "\(index + 1)\n\(timestamp(cue.start)) --> \(timestamp(cue.end))\n\(cue.text)\n"
        }.joined(separator: "\n")
    }

    static func timestamp(_ seconds: Double) -> String {
        let ms = Int((max(seconds, 0) * 1000).rounded())
        return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }
}

/// Draws a subtitle as white text on a rounded translucent plate, placed in output-frame coordinates.
final class SubtitleRenderer {
    private let canvas: CGSize
    private let font: CTFont
    private let fontSize: CGFloat
    private let maxLineWidth: CGFloat
    private let bottomInset: CGFloat

    init(canvas: CGSize) {
        self.canvas = canvas
        let portrait = canvas.height > canvas.width
        fontSize = (min(canvas.width, canvas.height) * 0.042).rounded()
        font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        maxLineWidth = canvas.width * (portrait ? 0.82 : 0.68)
        // In 9:16 keep clear of the captions and buttons that social apps draw at the bottom.
        bottomInset = canvas.height * (portrait ? 0.17 : 0.07)
    }

    func image(for text: String) -> CIImage? {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
        ]
        let string = NSAttributedString(string: text, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(string as CFAttributedString)

        var lines: [CTLine] = []
        var location = 0
        while location < string.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, location, Double(maxLineWidth))
            guard count > 0 else { break }
            lines.append(CTTypesetterCreateLine(typesetter, CFRange(location: location, length: count)))
            location += count
        }
        guard !lines.isEmpty else { return nil }

        let widths = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth($0)) }
        let ascent = CTFontGetAscent(font)
        let descent = CTFontGetDescent(font)
        let lineHeight = ((ascent + descent) * 1.18).rounded(.up)
        let padX = fontSize * 0.6
        let padY = fontSize * 0.35
        let width = Int((widths.max()! + padX * 2).rounded(.up))
        let height = Int((CGFloat(lines.count) * lineHeight + padY * 2).rounded(.up))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let plate = CGRect(x: 0, y: 0, width: width, height: height)
        let radius = fontSize * 0.4
        context.setFillColor(CGColor(gray: 0, alpha: 0.55))
        context.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.fillPath()

        context.textMatrix = .identity
        let extraLeading = (lineHeight - ascent - descent) / 2
        for (index, line) in lines.enumerated() {
            let top = CGFloat(height) - padY - lineHeight * CGFloat(index)
            let baseline = top - extraLeading - ascent
            context.textPosition = CGPoint(x: (CGFloat(width) - widths[index]) / 2, y: baseline)
            CTLineDraw(line, context)
        }

        guard let cgImage = context.makeImage() else { return nil }
        let x = ((canvas.width - CGFloat(width)) / 2).rounded()
        return CIImage(cgImage: cgImage).transformed(by: CGAffineTransform(translationX: x, y: bottomInset.rounded()))
    }
}
