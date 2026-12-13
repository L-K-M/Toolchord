import AppKit
import QuartzCore

/// Movable type: when a result changes, its characters move to their new
/// places instead of being replaced.
///
/// The result stays a real, selectable `CodeTextView`. When it changes, the
/// stage reads where the old and new text are drawn, hides the text view,
/// and animates one layer per visible character on ``view`` from the old
/// layout to the new one: characters that survive glide, characters that
/// only change case turn over, new ones flap down into place, and removed
/// ones drop out. When the motion ends the layers are removed and the text
/// view shows again, drawn exactly where the layers stopped.
///
/// Motion never gates anything: the session copies, navigates, and edits
/// at once, and a new change takes over the glyphs where they are on
/// screen. Only changes the user just caused move (a key press or click in
/// the panel); everything else, such as the panel opening or a theme
/// change, just appears. Reduce Motion and Settings turn motion off.
@MainActor
final class TypeStage {
    /// How a result view's changes should move.
    enum Register {
        /// The search preview: choosing tools, options, and pasting.
        case browse
        /// An open tool's result while its input is edited.
        case typing
    }

    /// What the next change is about to be, told by the panel just before
    /// it changes the session.
    enum Cue {
        /// Input was pasted: it lands face down where the result will be.
        case paste(NSAttributedString)
        /// A generator is about to make a new value.
        case regenerate
    }

    /// The glyphs a morph starts from, and the stage's layers for them.
    private struct Source {
        let snapshot: GlyphSnapshot
        let actors: [Actor]?
    }

    /// One character on stage, drawn by its own layer.
    private final class Actor {
        let layer = CALayer()
        var glyph: CapturedGlyph

        init(glyph: CapturedGlyph) {
            self.glyph = glyph
        }
    }

    let view = TypeStageView()
    /// Settings ▸ Animate results.
    var isEnabled = true
    var sounds: TypeSounds?

    private let glyphLayer = CALayer()
    private let clipMask = CAShapeLayer()
    private let pictures = GlyphImageCache()
    /// Layers standing for the glyphs on screen, moving or at rest.
    private var actors: [Actor] = []
    /// Layers on their way out, removed when their departure ends.
    private var departing: [CALayer] = []
    private weak var hiddenView: CodeTextView?
    /// Increments when a pending morph start or finish must no longer run.
    private var morphToken = 0
    /// Increments when a pending ghost timeout must no longer run.
    private var ghostToken = 0
    private var cue: (cue: Cue, time: CFTimeInterval)?
    private var lastInteraction: CFTimeInterval = -.infinity
    private var lastMorph: CFTimeInterval = -.infinity
    private var lastRegister = Register.browse
    /// Whether the text the glyphs on stage stand for goes on below them.
    private var actorsContinueBelow = false
    private var scrollObserver: NSObjectProtocol?
    /// Slows every motion down for design review; `TOOLCHORD_SLOW_MOTION=5`
    /// plays it five times slower.
    private let timeScale: Double = {
        let value = ProcessInfo.processInfo.environment["TOOLCHORD_SLOW_MOTION"].flatMap(Double.init) ?? 1
        return min(max(value, 1), 20)
    }()

    /// How often a new result view is checked for its layout before the
    /// stage gives up and just shows it; 8 ms apart.
    private static let layoutAttempts = 6
    init() {
        glyphLayer.masksToBounds = false
        glyphLayer.mask = clipMask
        view.layer?.addSublayer(glyphLayer)
    }

    // MARK: - Signals from the panel

    /// A key press or click in the panel: changes in the next moment are the
    /// user's own and should move. A click also ends motion at once, so
    /// text can be selected right away.
    func noteInteraction(isPointer: Bool) {
        lastInteraction = CACurrentMediaTime()
        if isPointer && !actors.isEmpty {
            finishNow()
        }
    }

    func prepare(for cue: Cue) {
        self.cue = (cue, CACurrentMediaTime())
    }

    /// Clears the stage, for example when the panel closes.
    func reset() {
        finishNow()
        for layer in departing { layer.removeFromSuperlayer() }
        departing.removeAll()
        cue = nil
    }

    private var wantsMotion: Bool {
        isEnabled
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && view.window?.isVisible == true
            && CACurrentMediaTime() - lastInteraction < TypeMotion.interactionWindow * timeScale
    }

    // MARK: - Signals from result views

    /// Call just before `textView` replaces its text with a different
    /// result. While the change should move, the stage takes over drawing
    /// the current text and hides the view, so nothing flickers while the
    /// new text is laid out.
    func willReplaceText(in textView: CodeTextView) {
        guard wantsMotion else { return }
        if actors.isEmpty {
            guard let snapshot = GlyphCapture.snapshot(of: textView) else { return }
            setClip(snapshot.clip)
            actors = snapshot.glyphs.compactMap { makeActor(for: $0, faceDown: false) }
            actorsContinueBelow = snapshot.continuesBelow
            for actor in actors { actor.layer.opacity = Float(snapshot.alpha) }
        }
        hide(textView)
    }

    /// Call after `textView` shows new text. A new result view takes over
    /// whatever the previous one left on stage.
    func present(_ textView: CodeTextView, register: Register) {
        guard !actors.isEmpty || wantsMotion else {
            finishNow()
            return
        }
        morphToken += 1
        ghostToken += 1
        let token = morphToken
        stopObservingScroll()
        hide(textView)
        lastRegister = register
        // The text view lays out its new text before the next turn of the run loop.
        DispatchQueue.main.async { [weak self, weak textView] in
            guard let self, let textView else { return }
            self.begin(token: token, textView: textView, register: register, attempt: 0)
        }
    }

    /// Call when a result view is about to disappear, for example because
    /// another tool was chosen: its glyphs stay on stage for a moment so the
    /// next result can take them over.
    func resultViewWillLeave(_ textView: CodeTextView) {
        if hiddenView === textView {
            // Its own start or finish must not run any more; the glyphs stay.
            morphToken += 1
            hiddenView = nil
            stopObservingScroll()
        }
        if actors.isEmpty {
            // Full strength: a leaving result may be dimmed for a moment while
            // the next evaluates, and starting from that dim reads as a flicker.
            guard wantsMotion, let snapshot = GlyphCapture.snapshot(of: textView) else { return }
            setClip(snapshot.clip)
            actors = snapshot.glyphs.compactMap { makeActor(for: $0, faceDown: false) }
            actorsContinueBelow = snapshot.continuesBelow
        }
        ghostToken += 1
        let token = ghostToken
        DispatchQueue.main.asyncAfter(deadline: .now() + TypeMotion.ghostLifetime * timeScale) { [weak self] in
            guard let self, token == self.ghostToken, self.hiddenView == nil else { return }
            self.dismissActors()
        }
    }

    // MARK: - Running a morph

    private func begin(token: Int, textView: CodeTextView, register: Register, attempt: Int) {
        guard token == morphToken else { return }
        guard let target = GlyphCapture.snapshot(of: textView) else {
            // Not in its window or laid out yet (SwiftUI inserts a new view
            // a moment after making it), or too many glyphs to move.
            if attempt < Self.layoutAttempts {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self, weak textView] in
                    guard let self, let textView else { return }
                    self.begin(token: token, textView: textView, register: register, attempt: attempt + 1)
                }
            } else {
                finishNow()
            }
            return
        }

        let now = CACurrentMediaTime()
        var motion = register == .typing ? TypeMotion.typing : .browse
        if now - lastMorph < TypeMotion.hurryWindow * timeScale { motion = motion.hurried }
        lastMorph = now

        var source: Source?
        var isLanding = false
        var isClatter = false
        if let cue, now - cue.time < TypeMotion.interactionWindow * timeScale {
            self.cue = nil
            switch cue.cue {
            case .paste(let input):
                // New input: the old result drops away while the input lands
                // face down and turns into the new result.
                if let faceDown = GlyphCapture.faceDownLayout(of: input, like: textView) {
                    dismissActors()
                    source = Source(snapshot: faceDown, actors: nil)
                    isLanding = true
                }
            case .regenerate:
                isClatter = true
            }
        }
        if source == nil, !actors.isEmpty {
            source = liveSource()
        }

        // Glyphs travel within both the old and the new result's area, so
        // text leaving a tall result is seen collapsing into a short one.
        setClip(source.map { $0.snapshot.clip.union(target.clip) } ?? target.clip)
        let sourceGlyphs = source?.snapshot.glyphs ?? []
        let plan = MorphPlan.make(
            from: sourceGlyphs.map(\.glyph),
            to: target.morphGlyphs,
            sourceContinues: source?.snapshot.continuesBelow ?? false,
            targetContinues: target.continuesBelow
        )
        if plan.strategy == .replace && !isClatter && register == .browse && hasSameCells(sourceGlyphs, target.glyphs) {
            // Same layout, different characters, such as a new UUID after
            // switching between generators: clatter like a departures board.
            isClatter = true
        }

        var sourceActors = source?.actors ?? []
        var actorFor: [Int: Actor] = [:]
        for (index, actor) in sourceActors.enumerated() { actorFor[index] = actor }
        sourceActors.removeAll()
        let faceDown = source?.snapshot.isFaceDown ?? false
        let sourceAlpha = Float(source?.snapshot.alpha ?? 1)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var end = 0.0
        var newActors: [Actor] = []
        var cellsTaken: [CellKey: Actor] = [:]

        // Departures first, so a clatter can reuse a departing glyph's cell.
        for index in plan.departures {
            let glyph = sourceGlyphs[index]
            guard let actor = actorFor.removeValue(forKey: index) ?? makeActor(for: glyph, faceDown: faceDown) else { continue }
            if isClatter {
                cellsTaken[CellKey(glyph.cell)] = actor
                continue
            }
            let delay = isLanding ? 0 : min(Double(index) * 0.002, 0.08) * timeScale
            end = max(end, depart(actor.layer, delay: delay, motion: motion, seed: index))
        }

        for (index, glyph) in target.glyphs.enumerated() {
            let readingDelay = min(Double(index) * motion.arrivalStagger, 0.16)
            if let sourceIndex = plan.sources[index] {
                let from = sourceGlyphs[sourceIndex]
                let existing = actorFor.removeValue(forKey: sourceIndex)
                guard let actor = existing ?? makeActor(for: from, faceDown: faceDown) else { continue }
                if existing == nil { actor.layer.opacity = sourceAlpha }
                let lineDelay = min(Double(from.glyph.line) * motion.lineStagger, motion.maximumStagger)
                let delay = ((isLanding ? TypeMotion.landing : 0) + lineDelay) * timeScale
                if isLanding {
                    land(actor.layer, line: from.glyph.line)
                }
                end = max(end, move(actor, to: glyph, delay: delay, motion: motion, turnsOver: plan.changed.contains(index), landing: isLanding))
                newActors.append(actor)
            } else if isClatter {
                let previous = cellsTaken.removeValue(forKey: CellKey(glyph.cell))
                if let previous, previous.glyph.glyph.text == glyph.glyph.text {
                    // A character that stays, such as a UUID's hyphen, holds still.
                    end = max(end, move(previous, to: glyph, delay: 0, motion: motion, turnsOver: false, landing: false))
                    newActors.append(previous)
                    continue
                }
                guard let actor = previous ?? makeActor(for: glyph, faceDown: false) else { continue }
                let column = Double(newActors.count)
                let delay = min(column * TypeMotion.clatterColumnStagger, TypeMotion.clatterMaximumStagger) * timeScale
                end = max(end, clatter(actor, to: glyph, delay: delay, alphabet: target.glyphs, seed: index))
                newActors.append(actor)
            } else {
                guard let actor = makeActor(for: glyph, faceDown: false) else { continue }
                let delay = (motion.arrivalDelay + (isLanding ? TypeMotion.landing : 0) + readingDelay) * timeScale
                end = max(end, arrive(actor.layer, delay: delay, motion: motion))
                newActors.append(actor)
            }
        }
        // Source layers that neither moved nor left, such as a clatter's
        // cells with no new character.
        for actor in actorFor.values { end = max(end, depart(actor.layer, delay: 0, motion: motion, seed: 0)) }
        for actor in cellsTaken.values { end = max(end, depart(actor.layer, delay: 0, motion: motion, seed: 1)) }
        CATransaction.commit()

        actors = newActors
        actorsContinueBelow = target.continuesBelow
        removeStrayLayers()
        observeScroll(of: textView)
        playSound(hasResult: !target.glyphs.isEmpty, landing: isLanding, clatter: isClatter, register: register, motion: motion, end: end)

        DispatchQueue.main.asyncAfter(deadline: .now() + end + 0.02) { [weak self] in
            guard let self, token == self.morphToken else { return }
            self.finishNow()
        }
    }

    /// Ends motion now: removes the stage's layers and shows the text view.
    private func finishNow() {
        morphToken += 1
        ghostToken += 1
        stopObservingScroll()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for actor in actors { actor.layer.removeFromSuperlayer() }
        CATransaction.commit()
        actors.removeAll()
        removeStrayLayers()
        if let hiddenView {
            hiddenView.isStaged = false
            self.hiddenView = nil
        }
    }

    /// Removes layers that are neither on stage nor leaving it, such as
    /// those of a morph that a faster change replaced before it started.
    private func removeStrayLayers() {
        let kept = Set(actors.map { ObjectIdentifier($0.layer) } + departing.map { ObjectIdentifier($0) })
        for layer in glyphLayer.sublayers ?? [] where !kept.contains(ObjectIdentifier(layer)) {
            layer.removeFromSuperlayer()
        }
    }

    /// Sends every glyph on stage away, for example when the next result
    /// isn't text.
    private func dismissActors() {
        guard !actors.isEmpty else { return }
        let motion = lastRegister == .typing ? TypeMotion.typing : TypeMotion.browse
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, actor) in actors.enumerated() {
            let shown = actor.layer.presentation()
            actor.layer.removeAllAnimations()
            if let shown {
                actor.layer.position = shown.position
                actor.layer.opacity = shown.opacity
            }
            _ = depart(actor.layer, delay: min(Double(index) * 0.002, 0.06) * timeScale, motion: motion, seed: index)
        }
        CATransaction.commit()
        actors.removeAll()
    }

    /// The glyphs on stage as a source, frozen where they are on screen now.
    private func liveSource() -> Source {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var glyphs: [CapturedGlyph] = []
        for actor in actors {
            let shown = actor.layer.presentation() ?? actor.layer
            let position = shown.position
            // The cell moved with its layer: from where the glyph is headed
            // to where it is now.
            let delta = CGPoint(x: position.x - actor.layer.position.x, y: position.y - actor.layer.position.y)
            let cell = actor.glyph.cell.offsetBy(dx: delta.x, dy: delta.y)
            let opacity = shown.opacity
            actor.layer.removeAllAnimations()
            actor.layer.position = position
            actor.layer.opacity = opacity
            actor.layer.transform = CATransform3DIdentity
            glyphs.append(CapturedGlyph(glyph: actor.glyph.glyph, cell: cell, baseline: actor.glyph.baseline, font: actor.glyph.font, color: actor.glyph.color))
        }
        CATransaction.commit()
        let snapshot = GlyphSnapshot(glyphs: glyphs, clip: view.convert(clipRect, to: nil), continuesBelow: actorsContinueBelow)
        let live = actors
        actors.removeAll()
        return Source(snapshot: snapshot, actors: live)
    }

    // MARK: - The vocabulary

    /// Glides `actor` to `glyph`'s cell. Returns when the motion ends, in
    /// seconds from now.
    private func move(_ actor: Actor, to glyph: CapturedGlyph, delay: Double, motion: TypeMotion, turnsOver: Bool, landing: Bool) -> Double {
        let layer = actor.layer
        let from = (layer.presentation() ?? layer).position
        let oldContents = layer.contents
        guard let placement = placement(for: glyph, faceDown: false) else { return 0 }
        actor.glyph = glyph
        layer.bounds = placement.bounds
        layer.position = placement.position
        layer.contents = placement.image
        let startOpacity = layer.opacity
        layer.opacity = 1
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let duration = motion.glide * 1.6 * timeScale

        let glide = CASpringAnimation(perceptualDuration: motion.glide * timeScale, bounce: motion.bounce)
        glide.keyPath = "position"
        glide.fromValue = NSValue(point: from)
        glide.toValue = NSValue(point: placement.position)
        glide.duration = duration
        glide.beginTime = now + delay
        // Landing type holds where it landed until the glide starts; the
        // landing animation keeps it there.
        glide.fillMode = landing ? .removed : .backwards
        layer.add(glide, forKey: "glide")

        if startOpacity < 1 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = startOpacity
            fade.toValue = 1
            fade.duration = motion.glide * timeScale
            fade.beginTime = now + delay
            fade.fillMode = .backwards
            layer.add(fade, forKey: "brighten")
        }

        let distance = hypot(placement.position.x - from.x, placement.position.y - from.y)
        if turnsOver {
            // The old letterform turns away and the new one turns in.
            let half = motion.arrival * 0.5 * timeScale
            let flip = CAKeyframeAnimation(keyPath: "transform")
            flip.values = [CATransform3DIdentity, flap(.pi / 2), flap(-.pi / 2), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
            flip.keyTimes = [0, 0.5, 0.5, 1]
            flip.duration = half * 2
            flip.beginTime = now + delay + motion.glide * 0.25 * timeScale
            layer.add(flip, forKey: "flip")
            let swap = CAKeyframeAnimation(keyPath: "contents")
            swap.values = [oldContents as Any, placement.image]
            swap.keyTimes = [0, 0.5, 1]
            swap.calculationMode = .discrete
            swap.duration = half * 2
            swap.beginTime = flip.beginTime
            swap.fillMode = .backwards
            layer.add(swap, forKey: "swap")
        } else if motion.lifts && distance > 28 {
            // Picked up, carried, and set down: a long move rises a little.
            let lift = CAKeyframeAnimation(keyPath: "transform.scale")
            lift.values = [1, 1.14, 1]
            lift.keyTimes = [0, 0.4, 1]
            lift.duration = motion.glide * timeScale
            lift.beginTime = now + delay
            layer.add(lift, forKey: "lift")
        }
        if landing, let blank = self.placement(for: glyph, faceDown: true) {
            // Face-down type turns face up while it travels.
            let reveal = CABasicAnimation(keyPath: "contents")
            reveal.fromValue = blank.image
            reveal.toValue = placement.image
            reveal.duration = motion.glide * 0.6 * timeScale
            reveal.beginTime = now + delay + motion.glide * 0.3 * timeScale
            reveal.fillMode = .backwards
            layer.add(reveal, forKey: "reveal")
        }
        return delay + duration
    }

    /// Pasted input drops onto the page face down before it moves.
    private func land(_ layer: CALayer, line: Int) {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let delay = min(Double(line) * 0.006, 0.05) * timeScale
        let drop = CABasicAnimation(keyPath: "position.y")
        drop.fromValue = layer.position.y + TypeMotion.landingDrop
        drop.toValue = layer.position.y
        drop.duration = TypeMotion.landing * timeScale
        drop.beginTime = now + delay
        drop.timingFunction = CAMediaTimingFunction(name: .easeOut)
        drop.fillMode = .both
        drop.isRemovedOnCompletion = false
        layer.add(drop, forKey: "land")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = TypeMotion.landing * 0.6 * timeScale
        fade.beginTime = now + delay
        fade.fillMode = .backwards
        layer.add(fade, forKey: "landFade")
    }

    /// A new glyph turns down into place like a split-flap card.
    private func arrive(_ layer: CALayer, delay: Double, motion: TypeMotion) -> Double {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let duration = motion.arrival * timeScale
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = motion.isTactile ? duration * 0.35 : duration
        fade.beginTime = now + delay
        fade.fillMode = .backwards
        layer.add(fade, forKey: "arrive")
        if motion.isTactile {
            let turn = CAKeyframeAnimation(keyPath: "transform")
            turn.values = [flap(-.pi / 2), flap(0.18), CATransform3DIdentity].map { NSValue(caTransform3D: $0) }
            turn.keyTimes = [0, 0.7, 1]
            turn.duration = duration
            turn.beginTime = now + delay
            turn.timingFunctions = [CAMediaTimingFunction(name: .easeIn), CAMediaTimingFunction(name: .easeOut)]
            turn.fillMode = .backwards
            layer.add(turn, forKey: "flap")
        }
        return delay + duration
    }

    /// A glyph drops out of the line, tumbling a little, and fades.
    private func depart(_ layer: CALayer, delay: Double, motion: TypeMotion, seed: Int) -> Double {
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let duration = motion.departure * timeScale
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = layer.opacity
        fade.toValue = 0
        let group = CAAnimationGroup()
        var animations: [CAAnimation] = [fade]
        if motion.isTactile {
            let drop = CABasicAnimation(keyPath: "position.y")
            drop.fromValue = layer.position.y
            drop.toValue = layer.position.y - motion.departureDrop
            let tumble = CABasicAnimation(keyPath: "transform.rotation.z")
            // A fixed pseudo-random tilt per glyph, so the same change
            // always falls the same way.
            let tilt = (Double((seed * 7_919) % 1000) / 1000 - 0.5) * 0.7
            tumble.fromValue = 0
            tumble.toValue = tilt
            animations += [drop, tumble]
        }
        group.animations = animations
        group.duration = duration
        group.beginTime = now + delay
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.fillMode = .backwards
        layer.opacity = 0
        layer.add(group, forKey: "depart")
        departing.append(layer)
        let end = delay + duration
        DispatchQueue.main.asyncAfter(deadline: .now() + end + 0.02) { [weak self, weak layer] in
            guard let layer else { return }
            layer.removeFromSuperlayer()
            self?.departing.removeAll { $0 === layer }
        }
        return end
    }

    /// A cell flips through a few characters of the new value's alphabet
    /// before it settles, like a departures board.
    private func clatter(_ actor: Actor, to glyph: CapturedGlyph, delay: Double, alphabet: [CapturedGlyph], seed: Int) -> Double {
        let layer = actor.layer
        let first = layer.contents
        guard let placement = placement(for: glyph, faceDown: false) else { return 0 }
        actor.glyph = glyph
        layer.bounds = placement.bounds
        layer.position = placement.position
        layer.contents = placement.image
        layer.opacity = 1
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let steps = TypeMotion.clatterSteps
        let step = TypeMotion.clatterStep * timeScale

        // Intermediate cards come from the new value's own characters of the
        // same kind, so a UUID's digits clatter through hex digits.
        let isWordCharacter = glyph.glyph.text.allSatisfy { $0.isLetter || $0.isNumber }
        let deck = alphabet.filter { candidate in candidate.glyph.text.allSatisfy { $0.isLetter || $0.isNumber } == isWordCharacter }
        let pool = deck.isEmpty ? alphabet : deck
        var cards: [Any] = []
        if let first { cards.append(first) }
        for card in 0..<steps {
            let pick = pool[(seed * 31 + card * 17 + 7) % pool.count]
            let stand = CapturedGlyph(glyph: pick.glyph, cell: glyph.cell, baseline: glyph.baseline, font: glyph.font, color: glyph.color)
            if let image = self.placement(for: stand, faceDown: false)?.image { cards.append(image) }
        }
        cards.append(placement.image)
        let count = cards.count
        let swap = CAKeyframeAnimation(keyPath: "contents")
        swap.values = cards
        swap.keyTimes = (0...count).map { NSNumber(value: Double($0) / Double(count)) }
        swap.calculationMode = .discrete
        swap.duration = step * Double(count)
        swap.beginTime = now + delay
        swap.fillMode = .backwards
        layer.add(swap, forKey: "clatter")

        // Each card falls from above the hinge to flat.
        var values: [NSValue] = []
        var times: [NSNumber] = []
        for card in 0..<count {
            let start = Double(card) / Double(count)
            let settle = (Double(card) + 0.6) / Double(count)
            values += [NSValue(caTransform3D: flap(-1.25)), NSValue(caTransform3D: CATransform3DIdentity)]
            times += [NSNumber(value: start), NSNumber(value: settle)]
        }
        values.append(NSValue(caTransform3D: CATransform3DIdentity))
        times.append(1)
        let turn = CAKeyframeAnimation(keyPath: "transform")
        turn.values = values
        turn.keyTimes = times
        turn.duration = swap.duration
        turn.beginTime = swap.beginTime
        layer.add(turn, forKey: "clatterTurn")
        return delay + swap.duration
    }

    /// A rotation about the glyph's horizontal axis, seen in perspective.
    private func flap(_ angle: CGFloat) -> CATransform3D {
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / 160
        return CATransform3DRotate(perspective, angle, 1, 0, 0)
    }

    // MARK: - Layers and geometry

    private struct Placement {
        let image: CGImage
        let bounds: CGRect
        let position: CGPoint
    }

    /// Where a layer for `glyph` goes, snapped to device pixels with the
    /// fraction drawn into its picture, as the text system draws it.
    private func placement(for glyph: CapturedGlyph, faceDown: Bool) -> Placement? {
        let scale = view.window?.backingScaleFactor ?? 2
        let cell = view.convert(glyph.cell, from: nil)
        let snapped = CGPoint(x: (cell.minX * scale).rounded(.down) / scale, y: (cell.minY * scale).rounded(.down) / scale)
        let quarter = 4 * scale
        let phase = CGPoint(
            x: ((cell.minX - snapped.x) * quarter).rounded() / quarter,
            y: ((cell.minY - snapped.y) * quarter).rounded() / quarter
        )
        guard let picture = pictures.picture(for: glyph, faceDown: faceDown, phase: phase, scale: scale, appearance: view.effectiveAppearance) else { return nil }
        let size = CGSize(width: CGFloat(picture.image.width) / scale, height: CGFloat(picture.image.height) / scale)
        let origin = CGPoint(x: snapped.x - picture.padding, y: snapped.y - picture.padding)
        return Placement(
            image: picture.image,
            bounds: CGRect(origin: .zero, size: size),
            position: CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        )
    }

    private func makeActor(for glyph: CapturedGlyph, faceDown: Bool) -> Actor? {
        guard let placement = placement(for: glyph, faceDown: faceDown) else { return nil }
        let actor = Actor(glyph: glyph)
        let layer = actor.layer
        layer.contentsScale = view.window?.backingScaleFactor ?? 2
        layer.contents = placement.image
        layer.bounds = placement.bounds
        layer.position = placement.position
        layer.actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "opacity": NSNull(), "transform": NSNull()]
        glyphLayer.addSublayer(layer)
        return actor
    }

    private var clipRect = CGRect.zero

    /// Glyphs show only inside the result's visible area.
    private func setClip(_ windowRect: CGRect) {
        let scale = view.window?.backingScaleFactor ?? 2
        let rect = view.convert(windowRect, from: nil)
        let snapped = CGRect(
            x: (rect.minX * scale).rounded(.down) / scale,
            y: (rect.minY * scale).rounded(.down) / scale,
            width: (rect.width * scale).rounded(.up) / scale,
            height: (rect.height * scale).rounded(.up) / scale
        )
        clipRect = snapped
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glyphLayer.frame = view.bounds
        clipMask.frame = view.bounds
        clipMask.path = CGPath(rect: snapped, transform: nil)
        CATransaction.commit()
    }

    /// A cell's position, to a quarter point, for pairing glyphs that share a cell.
    private struct CellKey: Hashable {
        let x: Int
        let y: Int

        init(_ cell: CGRect) {
            x = Int((cell.minX * 4).rounded())
            y = Int((cell.minY * 4).rounded())
        }
    }

    private func hasSameCells(_ source: [CapturedGlyph], _ target: [CapturedGlyph]) -> Bool {
        guard source.count == target.count, !source.isEmpty else { return false }
        return zip(source, target).allSatisfy { abs($0.cell.minX - $1.cell.minX) < 0.5 && abs($0.cell.minY - $1.cell.minY) < 0.5 }
    }

    private func hide(_ textView: CodeTextView) {
        if let hiddenView, hiddenView !== textView { hiddenView.isStaged = false }
        textView.isStaged = true
        hiddenView = textView
    }

    /// Scrolling the result mid-motion ends the motion, so the text never
    /// lags behind the scroll.
    private func observeScroll(of textView: CodeTextView) {
        stopObservingScroll()
        guard let clipView = textView.enclosingScrollView?.contentView else { return }
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finishNow() }
        }
    }

    private func stopObservingScroll() {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
    }

    // MARK: - Sound

    private func playSound(hasResult: Bool, landing: Bool, clatter: Bool, register: Register, motion: TypeMotion, end: Double) {
        guard let sounds, register == .browse else { return }
        if landing { sounds.play(.land) }
        if clatter {
            sounds.play(.clatter(duration: max(0.1, end)))
        } else if hasResult {
            // Most glyphs touch down around 60% of the glide.
            sounds.play(.settle, after: (landing ? TypeMotion.landing : 0) + motion.glide * 0.6 * timeScale)
        }
    }
}
