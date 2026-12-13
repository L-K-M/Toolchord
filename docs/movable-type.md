# Design note: Movable Type

Toolchord's whole job is turning one string of characters into another. You paste, read the preview, and press ⌘↵. The preview already follows ↑ and ↓ through the tools, but each result simply replaces the previous one, so the most interesting fact on screen, what a tool did to your text, goes unseen. This note explores three ways to make that loop something people enjoy using, and records the one this branch builds.

![Pasted minified JSON landing face down as blank pieces of type, unfolding into the indented tree, and turning face up into the formatted result.](images/movable-type-paste.png)

## Concept 1: Movable Type

**Inspired by:** every command transforms the *same characters*. Format, Minify, Escape, Sort Lines, and the case conversions keep most of your text and only rearrange, add, or drop pieces of it.

**Before:** the palette looks as it does today. **During:** when a result changes, its characters move instead of being replaced. Characters that survive slide to their new places on a spring (300 ms, slight overshoot), each line starting 7 ms after the one above, so a reflow unrolls downward. A letter that only changes case turns over on its horizontal axis. New characters flap down like split-flap cards (220 ms, 3.5 ms apart in reading order). Removed characters drop 14 points, tilting a few degrees, and fade. Pasted input lands *face down*: blank pieces of type in the shape of your text, tinted by token kind, with no letterforms. They unfold into the result and turn face up as they travel, so the privacy rule (pasted text is never shown in search) becomes part of the show. **After:** the real text view takes over at the exact pixels where the glyphs stopped, still selectable and readable by VoiceOver.

**You have to see this:** minified JSON blooms into an indented tree. Sort Lines shuffles whole lines into order while duplicates drop out. ⌘R on a UUID clatters every cell through hex digits like a departures board.

**Everyday:** motion never gates anything. ⌘↵ copies at once, a new key press takes the glyphs over from wherever they are, and holding ↓ shortens the motion so it never lags the keys. Only changes you just caused move. Typing in an open tool gets a quiet 160 ms register with no flaps. Reduce Motion and a Settings switch turn it off.

## Concept 2: Specimen

**Inspired by:** detection and privacy together. Toolchord knows what you pasted without ever showing it.

**Before:** the attachment row reads `Pasted · JWT · 155 bytes`. **During:** the row becomes a 56-point specimen slide showing the paste's anatomy, never its characters. A JWT splits along its two dots into three plies (header, claims, signature) sized by byte length. A URL hinges open at `?` and every `&` into parameter tiles. A Unix time becomes a dial with the hour hand set. Base64 shows a woven texture drawn from its byte histogram, and its entropy reads out in bits per byte. ← and → select a part, and the footer's copy target follows it ("Copy claims & Close"). **After:** the slide stays as a navigable map of the input.

**You have to see this:** a token dissected into labeled parts, with not one of its characters on screen.

**Everyday:** the slide replaces a row that exists already, costs 18 points of height, and every part is a labeled element for VoiceOver. The weakness is breadth: each of the twenty-odd input kinds needs its own anatomy, and an unknown kind falls back to a plain bar.

## Concept 3: Chord

**Inspired by:** the name, and the fact that detection already knows which tools fit. They could all answer at once.

**Before:** nothing changes until you hold ⌘. **During:** after a 180 ms hold (so a quick ⌘↵ never triggers it), the preview steps back and up to six suggested tools play together: each voice is one line of that tool's real output beside its name, stacked like strings. ↑ and ↓ solo a voice; releasing ⌘ selects it. Status is harmony. Copy & Close strums a major chord. A result with a warning, such as an unverified JWT signature, strums a suspended chord that never resolves. A refused copy is two low strings a semitone apart. **After:** the chosen tool's preview returns at full size.

**You have to see this:** hold one key and every fitting tool answers at once, so you pick by result rather than by name.

**Everyday:** inert unless held; six evaluations reuse the session's revision gate and cancellation. The risk is cost on large input, and that sound-led ideas wear thin unless they stay optional and quiet.

## The commitment: Movable Type

Movable Type concentrates on the one moment every use passes through: a result changing. It needs no per-tool design, because a single planner covers all 56 commands, custom tools included. It explains rather than decorates: the motion shows what Minify removed, what Escape added, and which letters a case conversion touched. It reads in a ten-second demo, and it rewards the keyboard path the palette is built around.

It also absorbs the best of the others. Face-down paste is Specimen's privacy-as-performance. The copy sounds are Chord's: copying is a plucked string, and the more complete the copy, the fuller the chord (one string for a field, two for Copy without closing, a strum for Copy & Close, suspended when the result carries a warning). Type settling is a few soft ticks, a paste lands with a low thump, and ⌘↵ with nothing to copy shakes the panel side to side. All sounds are synthesized in code, quiet, and follow the system's setting for interface sound effects.

How it works: the result stays a real TextKit 2 text view. When it changes, the stage reads where each visible character is drawn before and after, plans which characters are the same piece of type (reflow, whole lines, or a case-insensitive diff; otherwise replace), hides the text view, and animates one Core Animation layer per character on a click-through overlay. Glyph images are drawn at the text view's baseline and quarter-pixel phase with font smoothing, so the hand-over at the end does not shift by a pixel. The planner is pure and unit-tested in `MorphPlanTests`.

**Try it:** build the branch, paste minified JSON, and hold ↓. `TOOLCHORD_SLOW_MOTION=5` plays every motion five times slower for review.

## What I deliberately did not do

- **No motion on open, close, or Copy & Close.** Focus returns to your app the instant ⌘↵ succeeds; only a sound accompanies it. A flight back to the original app was tempting and would have cost the one thing a palette must not cost: time.
- **No shelves, wood, or paper.** The metaphor lives in behavior (type that is set, carried, and turned over), not in textures. The panel, list, keyboard map, and themes are unchanged.
- **No per-tool animation.** JWT claims fields, URL parameter lists, and swatches update in place. Only text results move, through one generic mechanism.
- **No motion that delays reading.** A result is readable within about 300 ms; beyond 2,400 visible characters, while you scroll, or for changes you didn't cause (a theme change, the panel opening), text appears at once.
- **No letterforms of pasted input in search.** Face-down type shows length, line shape, and token kinds, which the byte count and detected type already reveal.
- **Not merged.** This is a prototype on its own branch, for a decision about whether it belongs in the product, and whether its sounds should be on by default.
