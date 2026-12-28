// Sees clicks coming from how hard a finger presses.

/// Feed it every pressure reading, about 120 a second, with whether the trackpad is clicked down. It moves nothing and
/// knows nothing of time, so tests/main.swift can run it.
struct ClickPredictor {
    // Edit these to retune. Pressures are as the trackpad reports them: a resting finger is near 30, and a light click
    // comes at about 120.
    /// How many readings to look ahead. Four are about 33 ms.
    static let lookAhead: Float = 4
    /// Smaller changes than this are a finger resting or sliding...
    static let steady: Float = 6
    /// ...unless it already presses this hard, or is letting go. Then a slow click may be coming, and this counts.
    static let firm: Float = 60
    static let gentle: Float = 3
    /// A rise this big in one reading is a quick stab, whose click can come before the next reading.
    static let leap: Float = 25
    /// How close to a click's pressure counts as reaching it.
    static let pressMargin: Float = 13
    static let releaseMargin: Float = 10

    private(set) var pressure: Float = 0
    private var isDown = false
    /// The pressures at which clicks happen. They depend on the click setting in System Settings, so they are
    /// corrected with every click.
    private(set) var pressPoint: Float = 118
    private(set) var releasePoint: Float = 75

    /// Takes the next reading, or nil when no finger touches. Returns whether a click seems to be coming.
    mutating func read(_ newPressure: Float?, isDown nowDown: Bool) -> Bool {
        if nowDown != isDown {
            isDown = nowDown
            if pressure > 0 { learn() }
        }
        let now = newPressure ?? 0
        let change = now - pressure
        pressure = now
        guard newPressure != nil else { return false }
        let soon = now + change * Self.lookAhead
        if isDown { return change <= -Self.gentle && soon < releasePoint + Self.releaseMargin }
        if change >= Self.leap { return true }
        return change >= (now < Self.firm ? Self.steady : Self.gentle) && soon > pressPoint - Self.pressMargin
    }

    /// Learns from a click that just happened. Quick clicks overshoot, so the lightest presses and firmest releases say
    /// the most about where the click really is.
    private mutating func learn() {
        if isDown {
            let seen = min(max(pressure, 40), 250)
            pressPoint += (seen - pressPoint) * (seen < pressPoint ? 0.3 : 0.01)
        } else {
            let seen = min(max(pressure, 20), 200)
            releasePoint += (seen - releasePoint) * (seen > releasePoint ? 0.3 : 0.01)
        }
    }
}
