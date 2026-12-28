/// One visible character of a laid-out result, as the morph planner sees it:
/// what it reads and which logical line it sits on. Whitespace never
/// becomes a glyph, because it has nothing to draw.
struct MorphGlyph: Equatable, Sendable {
    /// A composed character sequence, such as `é` or an emoji.
    let text: String
    /// The paragraph the glyph belongs to, counted from the first one shown.
    /// Wrapped lines of one paragraph share it.
    let line: Int
}
