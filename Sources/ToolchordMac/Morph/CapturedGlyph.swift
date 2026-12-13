import AppKit

/// A visible character where a text view draws it: its cell in window
/// coordinates and what it takes to draw it identically elsewhere.
struct CapturedGlyph {
    let glyph: MorphGlyph
    /// The character's cell, its advance by the line's height, in window
    /// coordinates (origin at the bottom left).
    let cell: CGRect
    /// Distance from the top of the cell down to the baseline.
    let baseline: CGFloat
    let font: NSFont
    let color: NSColor
}

/// The glyphs a text view shows, and the visible area they are clipped to.
struct GlyphSnapshot {
    var glyphs: [CapturedGlyph]
    /// The scroll view's visible area in window coordinates.
    var clip: CGRect
    /// The text view's opacity when captured, so a dimmed result starts dimmed.
    var alpha: CGFloat = 1
    /// Drawn as blank pieces of type rather than letters, for pasted input
    /// that must not be shown.
    var isFaceDown = false
    /// The text goes on below the visible area: the glyphs are only its start.
    var continuesBelow = false

    var morphGlyphs: [MorphGlyph] { glyphs.map(\.glyph) }
}
