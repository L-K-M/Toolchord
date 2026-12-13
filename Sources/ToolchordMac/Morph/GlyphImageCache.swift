import AppKit
import CoreText

/// Pictures of single characters for the stage's glyph layers, drawn once
/// per character, color, font, and subpixel position.
///
/// A glyph is drawn the way the text view draws it, at the same baseline
/// and quarter-pixel phase, so the hand-over from the moving glyphs back to
/// the real text at the end of a morph doesn't shift or reweight anything.
/// Face-down glyphs are plain blocks with no letterform: pasted input shows
/// its shape, never its characters.
@MainActor
final class GlyphImageCache {
    /// A picture and where its cell sits inside it.
    struct Picture {
        let image: CGImage
        /// Room around the cell for strokes that overhang it.
        let padding: CGFloat
    }

    private struct Key: Hashable {
        let text: String
        let font: String
        let size: CGFloat
        let color: [CGFloat]
        let cell: CGSize
        let baseline: CGFloat
        let phase: CGPoint
        let scale: CGFloat
        let faceDown: Bool

        func hash(into hasher: inout Hasher) {
            hasher.combine(text)
            hasher.combine(font)
            hasher.combine(size)
            hasher.combine(color)
            hasher.combine(cell.width)
            hasher.combine(cell.height)
            hasher.combine(baseline)
            hasher.combine(phase.x)
            hasher.combine(phase.y)
            hasher.combine(scale)
            hasher.combine(faceDown)
        }
    }

    /// Plenty for a palette's worth of distinct characters in a few colors;
    /// beyond it the cache starts over rather than grow without bound.
    private static let capacity = 4_000
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private var pictures: [Key: Picture] = [:]

    /// The picture of `glyph` with its cell's corner offset by `phase` (a
    /// fraction of a pixel, in points).
    func picture(for glyph: CapturedGlyph, faceDown: Bool, phase: CGPoint, scale: CGFloat, appearance: NSAppearance) -> Picture? {
        let color = Self.components(of: glyph.color, in: appearance)
        let key = Key(
            text: faceDown ? "" : glyph.glyph.text,
            font: glyph.font.fontName,
            size: glyph.font.pointSize,
            color: color,
            cell: glyph.cell.size,
            baseline: glyph.baseline,
            phase: phase,
            scale: scale,
            faceDown: faceDown
        )
        if let cached = pictures[key] { return cached }
        guard let picture = draw(glyph, faceDown: faceDown, color: color, phase: phase, scale: scale) else { return nil }
        if pictures.count >= Self.capacity { pictures.removeAll(keepingCapacity: true) }
        pictures[key] = picture
        return picture
    }

    private func draw(_ glyph: CapturedGlyph, faceDown: Bool, color: [CGFloat], phase: CGPoint, scale: CGFloat) -> Picture? {
        let padding = ceil(glyph.font.pointSize * 0.5)
        let cell = glyph.cell.size
        let width = Int(ceil((cell.width + 2 * padding) * scale))
        let height = Int(ceil((cell.height + 2 * padding) * scale))
        guard width > 0, height > 0,
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: Self.colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ),
              let cgColor = CGColor(colorSpace: Self.colorSpace, components: color)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        // The context's origin is at the bottom left: the cell's top edge is
        // at padding + height, and the baseline sits `baseline` below it.
        let baselineY = padding + cell.height - glyph.baseline + phase.y
        if faceDown {
            // A blank piece of type: as wide as the character, as tall as a
            // lowercase letter, sitting on the baseline.
            let blockWidth = max(1.5, cell.width - 1.6)
            let blockHeight = max(2, glyph.font.xHeight * 1.08)
            let block = CGRect(x: padding + phase.x + (cell.width - blockWidth) / 2, y: baselineY, width: blockWidth, height: blockHeight)
            context.setFillColor(cgColor.copy(alpha: (color.last ?? 1) * 0.6) ?? cgColor)
            context.addPath(CGPath(roundedRect: block, cornerWidth: 1.4, cornerHeight: 1.4, transform: nil))
            context.fillPath()
        } else {
            // Text views draw with font smoothing, which thickens stems a
            // little; without it the moving glyphs look lighter than the
            // text they hand over to.
            context.setAllowsFontSmoothing(true)
            context.setShouldSmoothFonts(true)
            context.setAllowsFontSubpixelPositioning(true)
            context.setShouldSubpixelPositionFonts(true)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: glyph.font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor,
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: glyph.glyph.text, attributes: attributes))
            context.textPosition = CGPoint(x: padding + phase.x, y: baselineY)
            CTLineDraw(line, context)
        }
        guard let image = context.makeImage() else { return nil }
        return Picture(image: image, padding: padding)
    }

    /// `color` as sRGB components, resolved for `appearance` when it is a
    /// dynamic system or theme color.
    private static func components(of color: NSColor, in appearance: NSAppearance) -> [CGFloat] {
        var resolved = color.cgColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = color.cgColor
        }
        let converted = resolved.converted(to: colorSpace, intent: .defaultIntent, options: nil) ?? resolved
        return (converted.components ?? [0, 0, 0, 1]).map { ($0 * 1024).rounded() / 1024 }
    }
}
