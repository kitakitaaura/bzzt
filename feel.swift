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
    /// How strong a kick drum is, how quickly it comes in, and how long it lingers, both in ms.
    static let kick = 0.65
    static let kickRise = 10.0
    static let kickLinger = 40.0
    /// Bass drops by this share after a kick, so the next one stands out, and comes back over this many ms.
    static let kickRoom = 0.3
    static let roomLinger = 700.0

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

    /// How long the buzz stays silent after a click so the click stands out, in ms.
    static let clickPause = 110.0
    /// Played when a click came too suddenly to hush the buzz first. These are Apple's click waveforms: 1...6, 15
    /// or 16.
    static let press: Int32 = 6
    static let release: Int32 = 4

    /// The speaker volume at which the strength is exactly as set, in dB. It is 65% on the built-in speakers.
    static let usualVolume = -12.3
    /// How much of a change in volume the buzz follows. At 1 it would get as much quieter as the music does, and be
    /// hard to feel at low volume.
    static let volumeFollowed = 0.5
    /// Below this volume there is little sound to hide the motor, so the buzz follows much more closely. It is three
    /// presses of the volume key above silence.
    static let lowVolume = -36.0
    static let lowVolumeFollowed = 1.7

    /// What to multiply the strength by at this speaker volume, in dB. Muted, which is minus infinity, gives 0.
    static func share(volume: Double) -> Double {
        // The motor's force grows with the cube of the strength (see `Motor.softPulse`), so a third of the dB is enough.
        let change = (max(volume, lowVolume) - usualVolume) * volumeFollowed + min(0, volume - lowVolume) * lowVolumeFollowed
        return pow(10, change / 20 / 3)
    }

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
    private var kick = 0.0
    /// How much the bass makes way for kicks, 0 to 1.
    private var room = 0.0
    /// ms since the latest hit.
    private var age = 1e9

    init(chunk: Double) { self.chunk = chunk }

    /// How far a value moves in one step to follow its target over `ms`.
    private func share(_ ms: Double) -> Double { 1 - exp(-chunk / ms) }

    /// Remembers a hit that can't be played yet, because a click needs the motor.
    mutating func hold(tap: Float, kick newKick: Float) {
        hit = max(hit, Double(tap))
        kick = max(kick, Double(newKick))
        level = 0
        age = 0
    }

    /// Lets `ms` pass unfelt, because no finger was there. A long rumble is then still going when one comes back.
    mutating func skip(ms: Double, scene: Scene, depth: Float) {
        age += ms
        hit *= exp(-ms / Feel.tail(scene, depth: depth).linger)
        kick *= exp(-ms / Feel.kickLinger)
        room *= exp(-ms / Feel.roomLinger)
        level = 0
    }

    /// Moves one step on. `tap` is a new sudden sound, or 0. `limit` is the level past which the motor gets no stronger.
    /// Bass above it would leave a kick nowhere to go. Without kicks, neither `limit` nor `kick` changes anything.
    mutating func step(tap: Float, buzz: Float, kick newKick: Float = 0, depth: Float, scene: Scene, limit: Double = 1) -> Double {
        age = tap > 0 ? 0 : age + chunk
        // Until a hit has been judged, it feels like any other.
        let tail = age < Detector.depthTime ? Feel.usual : Feel.tail(scene, depth: depth)
        hit = max(Double(tap), hit * (1 - share(tail.linger)))
        kick = max(Double(newKick), kick * (1 - share(Feel.kickLinger)))
        room = max(kick, room * (1 - share(Feel.roomLinger)))
        let bass = Double(buzz) * Feel.bass
        let capped = bass + (min(bass, limit) - bass) * min(1, room * 3)
        let lowered = capped * (1 - Feel.kickRoom * room)
        let punch = min(Feel.kick, limit) * kick
        let target = max(lowered, hit * Feel.hit, punch)
        let rise = Feel.rise + (Feel.kickRise - Feel.rise) * kick
        level += (target - level) * share(target > level ? rise : tail.fade)
        return level
    }
}
