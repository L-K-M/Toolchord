import Foundation

/// The timings of a morph, in seconds. Everything that moves in the stage
/// reads its timing from here, so the whole vocabulary can be tuned in one
/// place and stays consistent.
///
/// The budget: a result is readable within about 300 ms of the key press
/// that changed it, and nothing ever waits for motion. Copy, typing, and
/// navigation act on the session immediately; motion only catches up.
struct TypeMotion: Equatable, Sendable {
    /// Matched glyphs glide on a spring of this perceptual duration.
    var glide: Double
    /// The spring's bounce: a little overshoot reads as type settling.
    var bounce: Double
    /// Each source line starts this much later than the one above, so a
    /// reflow unrolls downward.
    var lineStagger: Double
    var maximumStagger: Double
    /// New glyphs turn down into place like split-flap cards.
    var arrival: Double
    var arrivalStagger: Double
    var arrivalDelay: Double
    /// Departing glyphs drop out of the line and fade.
    var departure: Double
    var departureDrop: Double
    /// Whether arrivals flap and departures tumble, or both simply fade.
    var isTactile: Bool
    /// Whether long moves lift the glyph slightly off the page.
    var lifts: Bool

    /// Choosing a tool, changing an option: the full vocabulary.
    static let browse = TypeMotion(
        glide: 0.30, bounce: 0.14, lineStagger: 0.007, maximumStagger: 0.10,
        arrival: 0.22, arrivalStagger: 0.0035, arrivalDelay: 0.05,
        departure: 0.22, departureDrop: 14,
        isTactile: true, lifts: true
    )

    /// Typing in an open tool: quick and quiet, so the result keeps up with
    /// the keyboard without drawing the eye away from the input.
    static let typing = TypeMotion(
        glide: 0.16, bounce: 0, lineStagger: 0, maximumStagger: 0,
        arrival: 0.12, arrivalStagger: 0, arrivalDelay: 0,
        departure: 0.10, departureDrop: 0,
        isTactile: false, lifts: false
    )

    /// A morph that interrupts another, such as holding ↓ through the list:
    /// shorter and without stagger, so motion never falls behind the keys.
    var hurried: TypeMotion {
        var motion = self
        motion.glide *= 0.6
        motion.lineStagger = 0
        motion.maximumStagger = 0
        motion.arrival *= 0.6
        motion.arrivalStagger = 0
        motion.arrivalDelay = 0
        motion.departure *= 0.6
        motion.lifts = false
        return motion
    }

    /// Pasted input: the face-down type lands, then turns into the result.
    static let landing = 0.12
    static let landingDrop: Double = 10
    /// Regenerate: each cell clatters through a few characters, split-flap
    /// style, before it settles on the new value.
    static let clatterStep = 0.032
    static let clatterSteps = 3
    static let clatterColumnStagger = 0.011
    static let clatterMaximumStagger = 0.26
    /// A morph that starts within this long of the previous one is hurried.
    static let hurryWindow = 0.16
    /// Changes count as the user's own (and move) for this long after a key
    /// press or click in the panel; anything later, such as a theme change
    /// or the panel opening, just appears.
    static let interactionWindow = 0.8
    /// A result that left keeps its glyphs on stage this long, waiting for
    /// the next result to take them over, before they drop away.
    static let ghostLifetime = 0.24
}
