import Foundation

/// Toolchord's sounds, synthesized rather than recorded, so the app ships
/// no audio files and every sound is tuned to the others.
///
/// The vocabulary: type settling is a few soft ticks, like metal sorts
/// dropping into a composing stick; pasted input landing is a low, short
/// thump; a regenerated value clatters like a departures board. Copying is
/// a plucked string, and the more it completes, the fuller the chord: one
/// string for a field, two for Copy without closing, a strummed chord for
/// Copy & Close. A result that carries a warning, such as an unverified JWT
/// signature, strums a suspended chord that doesn't resolve. A refused copy
/// is two muted low strings a semitone apart.
///
/// All functions are pure and deterministic: the same arguments give the
/// same samples.
enum SoundSynth {
    static let sampleRate = 44_100.0

    enum Chord: Equatable, Sendable {
        /// C major, voiced C4 G4 C5 E5.
        case resolved
        /// Csus4, voiced C4 G4 C5 F5: the third is missing, so it hangs.
        case suspended

        var frequencies: [Double] {
            switch self {
            case .resolved: [261.63, 392.00, 523.25, 659.25]
            case .suspended: [261.63, 392.00, 523.25, 698.46]
            }
        }
    }

    // MARK: - Sounds

    /// Up to four strings of `chord`, strummed upward 22 ms apart.
    static func strum(_ chord: Chord, strings: Int) -> [Float] {
        let notes = Array(chord.frequencies.prefix(max(1, min(strings, 4))))
        var mix = [Float](repeating: 0, count: Int(sampleRate * 0.9))
        for (index, frequency) in notes.enumerated() {
            let note = pluck(frequency: frequency, duration: 0.85, brightness: 0.55, seed: UInt64(index + 1))
            add(note, into: &mix, at: Int(Double(index) * 0.022 * sampleRate), gain: 0.9 / Float(notes.count).squareRoot())
        }
        return normalized(fadeOut(mix, last: 0.08), peak: 0.22)
    }

    /// Two dull, low strings a semitone apart: the chord that won't play.
    static func refusal() -> [Float] {
        var mix = [Float](repeating: 0, count: Int(sampleRate * 0.32))
        add(pluck(frequency: 98.0, duration: 0.3, brightness: 0.15, seed: 11), into: &mix, at: 0, gain: 1)
        add(pluck(frequency: 103.83, duration: 0.3, brightness: 0.15, seed: 12), into: &mix, at: Int(0.012 * sampleRate), gain: 1)
        return normalized(fadeOut(mix, last: 0.06), peak: 0.3)
    }

    /// A few soft ticks of type settling into place.
    static func settle() -> [Float] {
        var mix = [Float](repeating: 0, count: Int(sampleRate * 0.08))
        let ticks: [(time: Double, gain: Float, pitch: Double)] = [(0, 1, 2_600), (0.013, 0.6, 3_100), (0.031, 0.35, 2_300)]
        for (index, tick) in ticks.enumerated() {
            add(click(pitch: tick.pitch, decay: 0.012, seed: UInt64(20 + index)), into: &mix, at: Int(tick.time * sampleRate), gain: tick.gain)
        }
        return normalized(fadeOut(mix, last: 0.02), peak: 0.09)
    }

    /// A low, short thump: pasted input landing face down.
    static func landing() -> [Float] {
        let count = Int(sampleRate * 0.09)
        var samples = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let time = Double(index) / sampleRate
            // A sine that drops from 150 Hz to 90 Hz as it fades.
            let frequency = 90 + 60 * exp(-time / 0.02)
            let phase = 2 * Double.pi * frequency * time
            samples[index] = Float(sin(phase) * exp(-time / 0.025))
        }
        add(click(pitch: 1_800, decay: 0.004, seed: 31), into: &samples, at: 0, gain: 0.25)
        return normalized(fadeOut(samples, last: 0.03), peak: 0.18)
    }

    /// Flaps falling for `duration` seconds, about one every 24 ms.
    static func clatter(duration: Double) -> [Float] {
        let length = min(max(duration, 0.05), 1.5)
        var mix = [Float](repeating: 0, count: Int(sampleRate * (length + 0.05)))
        var random = SplitMix(seed: 41)
        var time = 0.0
        var index: UInt64 = 0
        while time < length {
            let gain = Float(0.55 + 0.45 * random.unit())
            let pitch = 3_000 + 900 * random.unit()
            add(click(pitch: pitch, decay: 0.006, seed: 50 + index), into: &mix, at: Int(time * sampleRate), gain: gain)
            time += 0.018 + 0.012 * random.unit()
            index += 1
        }
        return normalized(fadeOut(mix, last: 0.04), peak: 0.07)
    }

    // MARK: - Building blocks

    /// A plucked string by the Karplus-Strong algorithm: a burst of noise
    /// circulating through a delay line one period long, averaged a little
    /// on every pass so the high partials die first. `brightness` from 0
    /// (felt) to 1 (pick) sets how much of the noise burst is smoothed.
    static func pluck(frequency: Double, duration: Double, brightness: Double, seed: UInt64) -> [Float] {
        let count = Int(sampleRate * duration)
        let period = max(2, Int((sampleRate / frequency).rounded()))
        var random = SplitMix(seed: seed)
        var line = (0..<period).map { _ in Float(random.unit() * 2 - 1) }
        // Soften the excitation for a duller string.
        let passes = Int((1 - min(max(brightness, 0), 1)) * 6)
        for _ in 0..<passes {
            var previous = line[period - 1]
            for index in 0..<period {
                let current = line[index]
                line[index] = (current + previous) * 0.5
                previous = current
            }
        }
        var output = [Float](repeating: 0, count: count)
        var position = 0
        let damping: Float = 0.996
        for index in 0..<count {
            let next = (position + 1) % period
            let value = line[position]
            output[index] = value
            line[position] = damping * 0.5 * (value + line[next])
            position = next
        }
        return fadeOut(output, last: min(0.08, duration / 4))
    }

    /// A short, pitched click: noise ringing a resonator that decays fast.
    static func click(pitch: Double, decay: Double, seed: UInt64) -> [Float] {
        let count = Int(sampleRate * decay * 6)
        var random = SplitMix(seed: seed)
        // A two-pole resonator, rung by a 1.5 ms burst of noise.
        let radius = exp(-1 / (decay * sampleRate))
        let theta = 2 * Double.pi * pitch / sampleRate
        let a1 = 2 * radius * cos(theta)
        let a2 = -radius * radius
        var y1 = 0.0
        var y2 = 0.0
        let burst = Int(sampleRate * 0.0015)
        var output = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let input = index < burst ? random.unit() * 2 - 1 : 0
            let y = input + a1 * y1 + a2 * y2
            y2 = y1
            y1 = y
            output[index] = Float(y)
        }
        return output
    }

    static func add(_ sound: [Float], into mix: inout [Float], at offset: Int, gain: Float) {
        guard offset < mix.count else { return }
        for index in 0..<min(sound.count, mix.count - offset) {
            mix[offset + index] += sound[index] * gain
        }
    }

    /// Scales `samples` so their loudest one is `peak`.
    static func normalized(_ samples: [Float], peak: Float) -> [Float] {
        let loudest = samples.reduce(0) { max($0, abs($1)) }
        guard loudest > 0 else { return samples }
        let gain = peak / loudest
        return samples.map { $0 * gain }
    }

    /// Fades the last `last` seconds out, so nothing ends in a click.
    static func fadeOut(_ samples: [Float], last: Double) -> [Float] {
        let fade = min(samples.count, Int(sampleRate * last))
        guard fade > 0 else { return samples }
        var result = samples
        for index in 0..<fade {
            result[samples.count - fade + index] *= Float(fade - index) / Float(fade)
        }
        return result
    }

    // MARK: - WAV

    /// 16-bit mono PCM in a WAV container, which `NSSound` plays directly.
    static func wav(_ samples: [Float]) -> Data {
        let rate = UInt32(sampleRate)
        let dataSize = UInt32(samples.count * 2)
        var data = Data()
        data.reserveCapacity(44 + Int(dataSize))
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(rate)
        append(rate * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        for sample in samples {
            append(Int16((max(-1, min(1, sample)) * Float(Int16.max)).rounded()))
        }
        return data
    }

    /// A small, fast, seedable random number generator, so the same sound
    /// is always the same.
    struct SplitMix {
        private var state: UInt64

        init(seed: UInt64) {
            state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        /// A uniform value in [0, 1).
        mutating func unit() -> Double {
            Double(next() >> 11) / Double(1 << 53)
        }
    }
}
