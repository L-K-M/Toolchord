import AppKit

/// The transparent layer above the palette that moving glyphs are drawn
/// on. It never takes clicks or accessibility focus: the real result text
/// view underneath stays the result, for selection, copying, and VoiceOver.
final class TypeStageView: NSView {
    init() {
        super.init(frame: .zero)
        // Layer-hosting: the stage manages its own layer tree.
        let root = CALayer()
        root.masksToBounds = false
        layer = root
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? { [] }
}
