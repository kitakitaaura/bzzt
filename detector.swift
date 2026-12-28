// Finds the sudden peaks ("taps") and the bass in a sound.

import Foundation

/// Follows the size of a signal, with separate times for rising and falling.
struct Follower {
    let rise: Float
    let fall: Float
    var value: Float = 0

    init(riseMS: Double, fallMS: Double, rate: Double) {
        rise = Float(1 - exp(-1000 / (riseMS * rate)))
        fall = Float(1 - exp(-1000 / (fallMS * rate)))
    }

    mutating func follow(_ x: Float) {
        value += (x > value ? rise : fall) * (x - value)
    }
}

/// A second-order Butterworth low-pass filter.
struct LowPass {
    private let b0, b1, b2, a1, a2: Float
    private var z1: Float = 0, z2: Float = 0

    init(hz: Double, rate: Double) {
        let w = 2 * Double.pi * hz / rate
        let alpha = sin(w) / 2.0.squareRoot()
        let a0 = 1 + alpha
        b0 = Float((1 - cos(w)) / 2 / a0)
        b1 = Float((1 - cos(w)) / a0)
        b2 = b0
        a1 = Float(-2 * cos(w) / a0)
        a2 = Float((1 - alpha) / a0)
    }

    mutating func filter(_ x: Float) -> Float {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }
}

/// Fires when a signal jumps well above its own recent size.
struct JumpDetector {
    var fast: Follower
    var slow: Follower
    private var armed = true

    init(rate: Double) {
        fast = Follower(riseMS: 1, fallMS: 60, rate: rate)
        slow = Follower(riseMS: 120, fallMS: 120, rate: rate)
    }

    mutating func jumped(_ x: Float) -> Bool {
        fast.follow(abs(x))
        slow.follow(fast.value)
        let base = max(slow.value, Detector.silence)
        if fast.value < base * 1.25 { armed = true }
        guard armed, fast.value > base * Detector.jump else { return false }
        armed = false
        return true
    }
}

/// Finds kick drums. A held bass note hides a kick from `JumpDetector`, which wants a sound to nearly double. This one
/// asks only how far the bass has climbed in the last few hundredths of a second, next to the strongest bass of late.
struct KickFinder {
    // Edit these to retune.
    /// A climb of this share of the strongest recent bass is where a kick starts to be felt, and where it is felt fully.
    static let faint: Float = 0.2
    static let full: Float = 0.5
    /// How much of the whole sound the bass must be for the same, so hum and voices don't count.
    static let thin: Float = 0.12
    static let solid: Float = 0.25
    /// A kick's tail can cancel a held bass note for a moment. When the note comes back, that is no new kick, so a climb
    /// that starts sooner than this after a kick doesn't count, in ms.
    static let kickGap = 100.0

    /// How strong the kick is right now, 0 to 1. It lasts about as long as `lookBack`.
    private(set) var strength: Float = 0

    /// Bass is measured in slices of 2 ms. The loudest of the last 8 is its size, because the slowest bass swings back
    /// only every 16 ms. The climb is measured from the lowest size in the last 24.
    private static let size = 8, lookBack = 24
    private let sliceSamples: Int
    private let topFall: Float
    private var peak: Float = 0
    private var filled = 0, slice = 0
    private var peaks: SIMD32<Float> = .zero
    private var sizes: SIMD32<Float> = .zero
    private var top: Float = 0
    private var isClimbing = false, isEcho = false
    private var sinceKick = 1000  // in slices

    init(rate: Double) {
        sliceSamples = Int(rate * 0.002)
        topFall = exp(-2 / 4000)  // 4 seconds
    }

    /// Takes one sample of bass, and how loud the whole sound has been of late.
    mutating func follow(_ bass: Float, loudness: Float) {
        peak = max(peak, abs(bass))
        filled += 1
        guard filled == sliceSamples else { return }
        slice += 1
        peaks[slice % 32] = peak
        (peak, filled) = (0, 0)
        var now: Float = 0
        for i in 0..<Self.size { now = max(now, peaks[(slice + 32 - i) % 32]) }
        sizes[slice % 32] = now
        var before = now
        for i in 0..<Self.lookBack { before = min(before, sizes[(slice + 32 - i) % 32]) }
        top = max(now, top * topFall)
        let climb = now < Detector.silence ? 0 : Self.ramp((now - before) / top, Self.faint, Self.full)
            * Self.ramp(now / max(loudness, Detector.silence), Self.thin, Self.solid)
        sinceKick = min(sinceKick + 1, 1000)
        if climb > 0 && !isClimbing { isEcho = Double(sinceKick) * 2 < Self.kickGap }
        if climb >= 0.3 && strength < 0.3 && !isEcho { sinceKick = 0 }
        isClimbing = climb > 0
        strength = isEcho ? 0 : climb
    }

    private static func ramp(_ x: Float, _ from: Float, _ to: Float) -> Float { min(1, max(0, (x - from) / (to - from))) }
}

/// Feed it samples with `process`. It allocates nothing, so it can run in an audio callback.
struct Detector {
    // Edit these to retune.
    /// Quieter than this counts as silence (about -54 dB).
    static let silence: Float = 0.002
    /// How many times louder than a moment ago a sound must get to be a tap.
    static let jump: Float = 1.8
    /// Shortest time between taps, in ms.
    static let tapGap = 90.0
    /// A sound peaks a little after it starts, so wait this long to judge its strength, in ms.
    static let settle = 3.0
    /// Until this long after the start, a tap can still get stronger, in ms.
    static let growth = 12.0
    /// How long to watch a hit before judging how deep it is, in ms. Bass takes a while to build up.
    static let depthTime = 40.0
    /// Only sound below this feeds the buzz, in Hz.
    static let bassHz = 100.0
    /// The buzz starts and stops at these shares of recent loudness.
    static let bassOn: Float = 0.3
    static let bassOff: Float = 0.05

    struct Tap {
        /// 0 to 1.
        var strength: Float
        /// How many samples before the end of the block the sound started.
        var age: Int
        /// False when this makes the previous tap stronger.
        var isNew: Bool
    }

    /// Current buzz strength, 0 to 1.
    private(set) var buzz: Float = 0
    /// How much of the latest hit is bass, 0 to 1. Settles `depthTime` after the hit.
    private(set) var depth: Float = 0
    /// How strong a kick drum is right now, 0 to 1.
    var kick: Float { kicks.strength }

    private var lowPass1: LowPass
    private var lowPass2: LowPass
    private var whole: JumpDetector
    private var low: JumpDetector
    private var kicks: KickFinder
    private var bass: Follower
    private var loudness: Follower  // recent loudness, which everything is measured against
    private var buzzing = false
    private var sinceTap: Int
    private var tapStrength: Float = 0
    private var hitPeak: Float = 0, hitBass: Float = 0
    private let gapSamples, settleSamples, growthSamples, depthSamples: Int

    init(rate: Double) {
        lowPass1 = LowPass(hz: Self.bassHz, rate: rate)
        lowPass2 = LowPass(hz: Self.bassHz, rate: rate)
        whole = JumpDetector(rate: rate)
        low = JumpDetector(rate: rate)
        kicks = KickFinder(rate: rate)
        bass = Follower(riseMS: 4, fallMS: 90, rate: rate)
        loudness = Follower(riseMS: 1, fallMS: 5000, rate: rate)
        gapSamples = Int(Self.tapGap / 1000 * rate)
        settleSamples = Int(Self.settle / 1000 * rate)
        growthSamples = Int(Self.growth / 1000 * rate)
        depthSamples = Int(Self.depthTime / 1000 * rate)
        sinceTap = gapSamples
    }

    /// Returns the block's tap, if there is one.
    mutating func process(_ samples: UnsafePointer<Float>, count: Int) -> Tap? {
        var tap: Tap?
        for i in 0..<count {
            let x = samples[i].isFinite ? samples[i] : 0
            let lowX = lowPass2.filter(lowPass1.filter(x))
            loudness.follow(abs(x))
            bass.follow(abs(lowX))
            kicks.follow(lowX, loudness: loudness.value)
            sinceTap = min(sinceTap + 1, gapSamples)
            let wholeJump = whole.jumped(x)
            // Bass that is a tiny part of the sound flutters, as in hiss or wind, so its jumps don't count.
            let lowJump = low.jumped(lowX) && low.fast.value > loudness.value * Self.bassOn
            if (wholeJump || lowJump) && sinceTap == gapSamples {
                sinceTap = 0
                tapStrength = 0
                (hitPeak, hitBass) = (0, 0)
            }
            if sinceTap <= depthSamples {
                hitPeak = max(hitPeak, whole.fast.value)
                hitBass = max(hitBass, low.fast.value)
                depth = min(1, hitBass / max(hitPeak, Self.silence))
            }
            if sinceTap >= settleSamples && sinceTap <= growthSamples {
                let size = min(1, max(whole.fast.value, low.fast.value) / max(loudness.value, Self.silence))
                let isNew = sinceTap == settleSamples
                if isNew || size > tapStrength * 1.15 {
                    tapStrength = max(0.25, size)
                    tap = Tap(strength: tapStrength, age: sinceTap + count - 1 - i, isNew: isNew || tap?.isNew == true)
                }
            }
        }
        let share = bass.value / max(loudness.value, Self.silence)
        let audible = bass.value > Self.silence
        buzzing = audible && share > (buzzing ? Self.bassOff : Self.bassOn)
        buzz = buzzing ? min(1, share) : 0
        return tap
    }
}
