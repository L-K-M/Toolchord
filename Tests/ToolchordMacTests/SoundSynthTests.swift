import AppKit
import Testing
@testable import ToolchordMac

@MainActor
@Suite struct SoundSynthTests {
    @Test func wavIsSixteenBitMonoPCMThatAppKitPlays() throws {
        let data = SoundSynth.wav([0, 0.5, -0.5, 1])
        #expect(data.count == 44 + 8)
        #expect(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        #expect(String(decoding: data[8..<16], as: UTF8.self) == "WAVEfmt ")
        // Channels and bits per sample.
        #expect(data[22] == 1 && data[34] == 16)
        #expect(NSSound(data: SoundSynth.wav(SoundSynth.settle())) != nil)
    }

    @Test func everySoundIsDeterministicQuietAndAudible() {
        let sounds: [[Float]] = [
            SoundSynth.strum(.resolved, strings: 4),
            SoundSynth.strum(.suspended, strings: 4),
            SoundSynth.strum(.resolved, strings: 1),
            SoundSynth.refusal(),
            SoundSynth.settle(),
            SoundSynth.landing(),
            SoundSynth.clatter(duration: 0.3),
        ]
        for sound in sounds {
            let peak = sound.reduce(0) { max($0, abs($1)) }
            #expect(peak > 0.01)
            #expect(peak <= 0.3 + 1e-6)
            // Nothing ends in a click.
            #expect(abs(sound.last ?? 1) < 0.001)
        }
        #expect(SoundSynth.strum(.resolved, strings: 4) == SoundSynth.strum(.resolved, strings: 4))
        #expect(SoundSynth.strum(.resolved, strings: 4) != SoundSynth.strum(.suspended, strings: 4))
    }

    @Test func aSuspendedChordReplacesTheThirdWithTheFourth() {
        let resolved = Set(SoundSynth.Chord.resolved.frequencies)
        let suspended = Set(SoundSynth.Chord.suspended.frequencies)
        #expect(resolved.subtracting(suspended) == [659.25])
        #expect(suspended.subtracting(resolved) == [698.46])
    }
}
