// The commands that steer `bzzt listen` while it runs: pause, resume, strength and status.

import Foundation

/// What the commands save, in this Mac's preferences for bzzt. `listen` looks at it a few times a second.
enum Settings {
    private static let store = UserDefaults.standard

    static var pausedUntil: Date? {
        get { store.object(forKey: "pausedUntil") as? Date }
        set { store.set(newValue, forKey: "pausedUntil") }
    }
    static var isPaused: Bool { pausedUntil.map { $0 > Date() } ?? false }

    /// Such as "paused until 14:30", or nil when it isn't.
    static var pauseNotice: String? {
        guard let until = pausedUntil, isPaused else { return nil }
        if until == .distantFuture { return "paused until bzzt resume" }
        let isToday = Calendar.current.isDateInToday(until)
        return "paused until \(until.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened))"
    }

    /// Whether `listen` gets softer and stronger with the speaker volume. It does unless switched off in the menu.
    static var followsVolume: Bool {
        get { !store.bool(forKey: "ignoresVolume") }
        set { store.set(!newValue, forKey: "ignoresVolume") }
    }

    /// How strong `listen` is, or nil for the usual.
    static var strength: Double? {
        get { (store.object(forKey: "strength") as? Double).flatMap { (0...1).contains($0) ? $0 : nil } }
        set { store.set(newValue, forKey: "strength") }
    }
}

/// Held by the copy of `bzzt listen` that has the motor.
enum ListenerLock {
    private static func open() -> Int32 {
        Darwin.open(NSHomeDirectory() + "/Library/Caches/io.github.kitakitaaura.bzzt.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    }

    static var isHeld: Bool {
        let file = open()
        if file < 0 { return false }
        defer { close(file) }  // which also lets go of the lock, if this got it
        return flock(file, LOCK_SH | LOCK_NB) != 0
    }

    /// Two copies would fight over the motor. The one started at login waits for its turn; any other says so and stops.
    static func take() {
        let file = open()  // left open on purpose: the lock lasts until this program ends, however it ends
        if file < 0 { return }
        while flock(file, LOCK_EX | LOCK_NB) != 0 {
            if getenv("BZZT_AT_LOGIN") == nil {
                print("bzzt listen is already running. Steer it with bzzt pause, resume, strength and status.")
                print("If it starts at login, `brew services stop bzzt` or `make autostop` turns that off, whichever you set up.")
                exit(0)
            }
            if stopRequested != 0 { exit(0) }
            sleep(2)
        }
    }
}

/// Runs a command that steers `listen`. `value` is what followed it, if anything.
func control(_ command: String, _ value: String?) {
    func number(in range: ClosedRange<Double>, _ need: String) -> Double? {
        guard let value else { return nil }
        guard let number = Double(value), range.contains(number) else { fail("\(command) needs \(need).", code: 64) }
        return number
    }
    if value != nil && ["resume", "status"].contains(command) { fail("\(command) takes nothing after it.", code: 64) }

    switch command {
    case "pause":
        let minutes = number(in: 1...10_000, "a number of minutes from 1 to 10000, or nothing")
        Settings.pausedUntil = minutes.map { Date() + $0 * 60 } ?? .distantFuture
    case "resume":
        Settings.pausedUntil = nil
    case "strength" where value == "default":
        Settings.strength = nil
    case "strength":
        if let strength = number(in: 0...1, "a number from 0 to 1, or \"default\"") { Settings.strength = strength }
    default:
        break
    }

    let set = Settings.strength ?? Style.quiet.strength, now = set * Speakers.share()
    let strength = "strength \(set.formatted())" + (Settings.strength == nil ? " (default)" : "")
        + (now == set ? "" : String(format: ", %.2f at this volume", now))
    guard let notice = Settings.pauseNotice else {
        print(ListenerLock.isHeld ? "listen is running, \(strength)" : "listen isn't running, \(strength)")
        return
    }
    print("listen is \(notice), \(strength)" + (ListenerLock.isHeld ? "" : ". It isn't running now"))
}
