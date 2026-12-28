import AppKit

/// Plays the palette's sounds (see ``SoundSynth`` for the vocabulary).
///
/// Sounds play only when Settings ▸ Play sounds is on and macOS plays user
/// interface sound effects (System Settings ▸ Sound). They are quiet, short,
/// and never repeat faster than a person can act: holding ↓ through the
/// list gives a soft patter, not a buzz.
@MainActor
final class TypeSounds: NSObject, NSSoundDelegate {
    enum Cue: Equatable {
        case settle
        case land
        case clatter(duration: Double)
        /// Copying: one string for a field, two for Copy without closing, a
        /// full strum for Copy & Close.
        case pluck(strings: Int, chord: SoundSynth.Chord)
        case refuse
    }

    /// Settings ▸ Play sounds.
    var isEnabled = true

    private var cache: [String: Data] = [:]
    private var playing: Set<NSSound> = []
    private var lastPlayed: [String: CFTimeInterval] = [:]
    /// Settling ticks closer together than this merge into one.
    private static let minimumInterval = 0.09

    func play(_ cue: Cue, after delay: Double = 0) {
        guard isEnabled, Self.systemPlaysInterfaceSounds else { return }
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.playNow(cue) }
        } else {
            playNow(cue)
        }
    }

    private func playNow(_ cue: Cue) {
        let key = Self.key(for: cue)
        let now = CACurrentMediaTime()
        if let last = lastPlayed[key], now - last < Self.minimumInterval { return }
        lastPlayed[key] = now
        let data = cache[key] ?? {
            let made = SoundSynth.wav(Self.samples(for: cue))
            cache[key] = made
            return made
        }()
        guard let sound = NSSound(data: data) else { return }
        sound.delegate = self
        playing.insert(sound)
        sound.play()
    }

    nonisolated func sound(_ sound: NSSound, didFinishPlaying flag: Bool) {
        MainActor.assumeIsolated {
            _ = playing.remove(sound)
        }
    }

    private static func key(for cue: Cue) -> String {
        switch cue {
        case .settle: "settle"
        case .land: "land"
        // Clatters are cached in 50 ms steps of length.
        case .clatter(let duration): "clatter-\(Int((duration * 20).rounded()))"
        case .pluck(let strings, let chord): "pluck-\(strings)-\(chord)"
        case .refuse: "refuse"
        }
    }

    private static func samples(for cue: Cue) -> [Float] {
        switch cue {
        case .settle: SoundSynth.settle()
        case .land: SoundSynth.landing()
        case .clatter(let duration): SoundSynth.clatter(duration: (duration * 20).rounded() / 20)
        case .pluck(let strings, let chord): SoundSynth.strum(chord, strings: strings)
        case .refuse: SoundSynth.refusal()
        }
    }

    /// System Settings ▸ Sound ▸ Play user interface sound effects; on unless
    /// it was turned off.
    private static var systemPlaysInterfaceSounds: Bool {
        UserDefaults.standard.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true
    }
}
