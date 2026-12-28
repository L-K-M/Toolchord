import AppKit

/// Reads where a TextKit 2 text view draws each visible character, so the
/// stage can draw the same characters itself while they move.
///
/// Only the visible area is read: a result can be a mebibyte long, but the
/// motion is for the part on screen. Beyond ``glyphLimit`` glyphs the result
/// changes without motion.
@MainActor
enum GlyphCapture {
    static let glyphLimit = 2_400
    /// Pasted input is laid out from this prefix only; more can't be on screen.
    private static let faceDownPrefix = 8_192

    /// The glyphs `textView` shows now, or nil if it isn't on screen, has
    /// more than ``glyphLimit`` visible glyphs, or isn't using TextKit 2.
    static func snapshot(of textView: NSTextView) -> GlyphSnapshot? {
        guard textView.window != nil,
              let layoutManager = textView.textLayoutManager,
              let storage = textView.textStorage,
              let clipView = textView.enclosingScrollView?.contentView
        else { return nil }
        let visible = textView.visibleRect
        guard visible.width > 1, visible.height > 1 else { return nil }
        guard let (glyphs, continues) = collect(
            layoutManager: layoutManager,
            text: storage,
            origin: textView.textContainerOrigin,
            visible: visible,
            fallbackFont: textView.font,
            fallbackColor: textView.textColor,
            toWindow: { textView.convert($0, to: nil) }
        ) else { return nil }
        return GlyphSnapshot(glyphs: glyphs, clip: clipView.convert(clipView.bounds, to: nil), alpha: textView.alphaValue, continuesBelow: continues)
    }

    /// How `text` would look at the top of `textView`'s visible area, set the
    /// same way: where pasted input lands, face down, before it turns into
    /// its result.
    static func faceDownLayout(of text: NSAttributedString, like textView: NSTextView) -> GlyphSnapshot? {
        guard textView.window != nil,
              let container = textView.textContainer,
              let clipView = textView.enclosingScrollView?.contentView
        else { return nil }
        let visible = textView.visibleRect
        guard visible.width > 1, visible.height > 1 else { return nil }

        let prefix = text.length > faceDownPrefix
            ? text.attributedSubstring(from: (text.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: 0, length: faceDownPrefix)))
            : text
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let offscreen = NSTextContainer(size: CGSize(width: container.size.width, height: .greatestFiniteMagnitude))
        offscreen.lineFragmentPadding = container.lineFragmentPadding
        layoutManager.textContainer = offscreen
        contentStorage.textStorage?.setAttributedString(prefix)

        // Lay the input out as if the view were scrolled to the top of it.
        let shift = visible.minY
        guard let (glyphs, continues) = collect(
            layoutManager: layoutManager,
            text: prefix,
            origin: textView.textContainerOrigin,
            visible: CGRect(x: visible.minX, y: 0, width: visible.width, height: visible.height),
            fallbackFont: textView.font,
            fallbackColor: textView.textColor,
            toWindow: { textView.convert($0.offsetBy(dx: 0, dy: shift), to: nil) }
        ) else { return nil }
        return GlyphSnapshot(
            glyphs: glyphs,
            clip: clipView.convert(clipView.bounds, to: nil),
            isFaceDown: true,
            continuesBelow: continues || prefix.length < text.length
        )
    }

    private static func collect(
        layoutManager: NSTextLayoutManager,
        text: NSAttributedString,
        origin: CGPoint,
        visible: CGRect,
        fallbackFont: NSFont?,
        fallbackColor: NSColor?,
        toWindow: (CGRect) -> CGRect
    ) -> (glyphs: [CapturedGlyph], continuesBelow: Bool)? {
        guard let contentManager = layoutManager.textContentManager else { return nil }
        let documentStart = layoutManager.documentRange.location
        let top = CGPoint(x: 0, y: max(0, visible.minY - origin.y))
        let start = layoutManager.textLayoutFragment(for: top)?.rangeInElement.location ?? documentStart
        let length = text.length
        let font = fallbackFont ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let color = fallbackColor ?? .textColor

        var glyphs: [CapturedGlyph] = []
        var line = 0
        var overflowed = false
        var continues = false
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY + origin.y > visible.maxY {
                continues = true
                return false
            }
            defer { line += 1 }
            let paragraphStart = contentManager.offset(from: documentStart, to: fragment.rangeInElement.location)

            for lineFragment in fragment.textLineFragments {
                let bounds = lineFragment.typographicBounds
                let lineTop = origin.y + frame.minY + bounds.minY
                if lineTop + bounds.height < visible.minY { continue }
                if lineTop > visible.maxY {
                    continues = true
                    break
                }

                let string = lineFragment.attributedString.string as NSString
                let range = lineFragment.characterRange
                let end = NSMaxRange(range)
                var index = range.location
                while index < end {
                    let composed = string.rangeOfComposedCharacterSequence(at: index)
                    index = NSMaxRange(composed)
                    let character = string.substring(with: composed)
                    if character.allSatisfy(\.isWhitespace) { continue }
                    let offset = paragraphStart + composed.location
                    guard offset < length else { continue }

                    let location = lineFragment.locationForCharacter(at: composed.location)
                    let nextX = index < end ? lineFragment.locationForCharacter(at: index).x : bounds.width
                    let attributes = text.attributes(at: offset, effectiveRange: nil)
                    let glyphFont = attributes[.font] as? NSFont ?? font
                    // Right-to-left runs can place the next character to the left.
                    let width = nextX > location.x ? nextX - location.x : glyphFont.pointSize * 0.6
                    let cell = CGRect(x: origin.x + frame.minX + bounds.minX + location.x, y: lineTop, width: width, height: bounds.height)
                    glyphs.append(CapturedGlyph(
                        glyph: MorphGlyph(text: character, line: line),
                        cell: toWindow(cell),
                        baseline: location.y,
                        font: glyphFont,
                        color: attributes[.foregroundColor] as? NSColor ?? color
                    ))
                    if glyphs.count > glyphLimit {
                        overflowed = true
                        return false
                    }
                }
            }
            return true
        }
        return overflowed ? nil : (glyphs, continues)
    }
}
