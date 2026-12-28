// Turns what was heard into how strongly the trackpad shakes. Nothing here touches the motor or the sound, so
// tests/main.swift can run it.

import Foundation

/// How sound feels. Edit these to retune.
enum Feel {
    /// How strong bass and sudden sounds are, before --strength.
    static let bass = 0.85
    static let hit = 0.6
    /// How gently a swell comes in, in ms. Lower feels more like a tap.
    static let rise = 25.0

    /// How a sound dies away: how slowly the swell fades, and how long a sudden sound lingers when no bass carries
    /// it, both in ms.
    struct Tail: Equatable {
        var fade: Double
        var linger: Double
    }
    static let usual = Tail(fade: 110, linger: 160)
    /// A gunshot or explosion with little bass.
    static let sharp = Tail(fade: 45, linger: 45)
    /// A gunshot or explosion with a lot of bass.
    static let deep = Tail(fade: 220, linger: 450)
    static let thunder = Tail(fade: 450, linger: 900)
    static let glass = Tail(fade: 35, linger: 35)
    /// How much of a bang must be bass for it to rumble, 0 to 1.
    static let deepShare: Float = 0.4
    /// While people talk, a sound must be this many times louder than everything lately to be felt. Voices reached
    /// 0.96 in tests.
    static let surprise: Float = 1.3
    /// The same for a few seconds after a sure bang, so the next ones come through.
    static let surpriseAfterBang: Float = 0.7

    /// How long the buzz stays silent after a click so the click stands out, in ms.
    static let clickPause = 110.0
    /// Played when a click came too suddenly to hush the buzz first. These are Apple's click waveforms: 1...6, 15
    /// or 16.
    static let press: Int32 = 6
    static let release: Int32 = 4

    /// The recogniser is late and sometimes wrong, so it never starts a hit or changes how one begins. It only
    /// decides how the rest of it dies away.
    static func tail(_ scene: Scene, depth: Float) -> Tail {
        switch scene.action {
        case .bang: return depth >= deepShare ? deep : sharp
        case .thunder: return thunder
        case .glass: return glass
        case nil: return usual
        }
    }
}

/// The shake's strength over time. Everything glides, so nothing strikes: sounds swell in, then fade.
struct Swell {
    /// How long one step lasts, in ms.
    let chunk: Double
    private(set) var level = 0.0
    private var hit = 0.0
    /// ms since the latest hit that was felt, and how deep it was.
    private var age = 1e9
    private var hitDepth: Float = 0

    init(chunk: Double) { self.chunk = chunk }

    /// How far a value moves in one step to follow its target over `ms`.
    private func share(_ ms: Double) -> Double { 1 - exp(-chunk / ms) }

    /// Voices would make the trackpad flutter, so while people talk only a real jolt gets through.
    private func allowed(_ tap: Float, _ surprise: Float, _ scene: Scene) -> Double {
        let needed = !scene.talking ? 0 : scene.isClear ? Feel.surpriseAfterBang : Feel.surprise
        return surprise < needed ? 0 : Double(tap)
    }

    /// Remembers a hit that can't be played yet, because a click needs the motor.
    mutating func hold(tap: Float, surprise: Float, scene: Scene) {
        hit = max(hit, allowed(tap, surprise, scene))
        level = 0
        age = 0
    }

    /// Moves one step on. `tap` is a new sudden sound, or 0.
    mutating func step(tap: Float, surprise: Float, buzz: Float, depth: Float, scene: Scene) -> Double {
        let tap = allowed(tap, surprise, scene)
        let buzz = scene.talking ? 0 : Double(buzz)
        age = tap > 0 ? 0 : age + chunk
        // Sounds that aren't felt, such as voices, mustn't change how this hit ends.
        if age < Detector.depthTime + chunk { hitDepth = depth }
        // Until a hit has been judged, it feels like any other.
        let tail = age < Detector.depthTime ? Feel.usual : Feel.tail(scene, depth: hitDepth)
        hit = max(tap, hit * (1 - share(tail.linger)))
        let target = max(buzz * Feel.bass, hit * Feel.hit)
        level += (target - level) * share(target > level ? Feel.rise : tail.fade)
        return level
    }
}
