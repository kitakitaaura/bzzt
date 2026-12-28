// `bzzt listen`: hears the Mac's own sound through a Core Audio tap and plays it on the trackpad. The sound is
// examined in memory as it passes and is never saved.

import CoreAudio
import CoreGraphics
import Foundation

func hostMS(_ hostTime: UInt64) -> Double { Double(AudioConvertHostTimeToNanos(hostTime)) / 1e6 }

/// What the audio callback has heard, for the motor loop to pick up.
final class Heard: @unchecked Sendable {
    struct News {
        var buzz: Float = 0
        var tap: Float = 0
        /// When macOS says the tap's sample was captured, on the same clock as nowMS(). That is up to 35 ms after the
        /// sound left for the speakers.
        var tapTime = 0.0
        var tapIsNew = false
        var surprise: Float = 0
        var depth: Float = 0
        /// How old the newest sample was when macOS delivered it, in ms.
        var lag = 0.0
        var updated = 0.0
        var anySound = false
    }

    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private var news = News()
    let wake = DispatchSemaphore(value: 0)

    init() { lock.initialize(to: os_unfair_lock()) }

    func report(buzz: Float, depth: Float, tap: Detector.Tap?, endTime: Double, rate: Double, sound: Bool) {
        os_unfair_lock_lock(lock)
        news.buzz = buzz
        news.depth = depth
        if let tap {
            news.tap = max(news.tap, tap.strength)
            news.surprise = max(news.surprise, tap.surprise)
            if tap.isNew {
                news.tapTime = endTime - Double(tap.age) * 1000 / rate
                news.tapIsNew = true
            }
        }
        news.updated = nowMS()
        news.lag = news.updated - endTime
        news.anySound = news.anySound || sound
        os_unfair_lock_unlock(lock)
        if buzz > 0 || tap != nil { wake.signal() }
    }

    /// Takes the pending tap, if any. The buzz counts as over if the audio callback has stopped.
    func take() -> News {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        var current = news
        news.tap = 0
        news.surprise = 0
        news.tapIsNew = false
        if nowMS() - current.updated > 50 { current.buzz = 0 }
        return current
    }
}

/// A live copy of everything the Mac is playing, mixed to one channel. Playback is not changed.
@available(macOS 14.2, *)
final class SystemAudio {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var recogniser: Recogniser?

    /// What the recogniser makes of the last second.
    var scene: Scene { recogniser?.scene ?? Scene() }

    init(into heard: Heard, verbose: Bool) {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.name = "bzzt"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        check(AudioHardwareCreateProcessTap(description, &tap))

        // A tap can only be read through a device, so make a private one that holds nothing else.
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "bzzt",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))
        let rate = Self.speedUp(device)
        var frames = UInt32(rate / 750)  // 1.3 ms
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(device, &address, 0, nil, 4, &frames)  // if refused, only the delay grows

        let recogniser = Recogniser(rate: rate) { if verbose { print("heard: \($0.name)") } }
        recogniser.start()
        self.recogniser = recogniser

        var detector = Detector(rate: rate)
        check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, input, inputTime, _, _ in
            let buffer = input.pointee.mBuffers
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let hit = detector.process(data, count: count)
            var sound = false, audible = false
            for i in 0..<count where data[i] != 0 {
                sound = true
                if abs(data[i]) > Detector.silence { audible = true; break }
            }
            recogniser.add(data, count: count, isSilent: !audible)
            let endTime = hostMS(inputTime.pointee.mHostTime) + Double(count) * 1000 / rate
            heard.report(buzz: detector.buzz, depth: detector.depth, tap: hit, endTime: endTime, rate: rate, sound: sound)
        })
        check(AudioDeviceStart(device, callback))
    }

    /// macOS holds back a fixed 1024 samples of a tap, so the faster they pass, the sooner they arrive: 23 ms at
    /// 44.1 kHz, 5 ms at 192 kHz. This changes only bzzt's own private device. Returns the rate it ends up with.
    private static func speedUp(_ device: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var wanted = 192_000.0
        let accepted = AudioObjectSetPropertyData(device, &address, 0, nil, 8, &wanted) == noErr
        var rate = 0.0
        // The change may take a moment to show.
        for _ in 0..<50 {
            var size = UInt32(MemoryLayout.size(ofValue: rate))
            AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
            if rate == wanted || (!accepted && rate > 0) { break }
            usleep(10_000)
        }
        if rate <= 0 { fail("macOS would not say how fast it delivers the system's sound.") }
        return rate
    }

    func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        recogniser?.stop()
        AudioHardwareDestroyAggregateDevice(device)
        AudioHardwareDestroyProcessTap(tap)
    }

    private func check(_ status: OSStatus) {
        if status != noErr { fail("macOS would not share the system's sound (error \(status)).") }
    }

    static func defaultOutput() -> AudioObjectID {
        var output = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: output))
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &output)
        return output
    }

    /// Whether any app is playing something.
    static func isPlaying() -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: running))
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(defaultOutput(), &address, 0, nil, &size, &running)
        return running != 0
    }
}

/// macOS asks for permission on behalf of the app that started a program, and refuses outright if that app
/// doesn't say why it wants sound. Terminal doesn't. So bzzt restarts itself as its own responsible program, and
/// macOS asks about bzzt, using the text in bzzt.plist.
func becomeOwnProgram() {
    let marker = "BZZT_OWN_PROGRAM"
    if getenv(marker) != nil { return }
    typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim"),
          let path = Bundle.main.executablePath else { return }
    setenv(marker, "1", 1)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC))
    _ = unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1)
    var pid: pid_t = 0
    // On success this replaces the running program and never returns.
    posix_spawn(&pid, path, nil, &attributes, CommandLine.unsafeArgv, environ)
}

/// Two copies would fight over the motor. The one started at login waits for its turn; any other says so and stops.
func waitToBeOnlyListener() {
    let path = NSHomeDirectory() + "/Library/Caches/io.github.kitakitaaura.bzzt.lock"
    // Left open on purpose: the lock lasts until this program ends, however it ends.
    let file = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    if file < 0 { return }
    while flock(file, LOCK_EX | LOCK_NB) != 0 {
        if getenv("BZZT_AT_LOGIN") == nil {
            print("bzzt listen is already running. If it starts at login, `make autostop` turns that off.")
            exit(0)
        }
        if stopRequested != 0 { exit(0) }
        sleep(2)
    }
}

let permissionHelp = """
An app is using the speakers, but bzzt hears only silence. If you can hear something, allow bzzt under
System Settings > Privacy & Security > Screen & System Audio Recording > System Audio Recording Only.
"""

/// Sees clicks coming. The motor also makes the trackpad's own clicks, and a buzz drowns them, so the buzz has to
/// stop just before one. Pressure climbs steadily for some 40 ms before a click, which gives enough warning.
final class ClickWatcher: @unchecked Sendable {
    enum Click { case press, release }

    /// The touch callback can't carry a reference, so it reaches the watcher through here.
    nonisolated(unsafe) private static var current: ClickWatcher?
    private static let onFrame: Motor.FrameCallback = { _, contacts, count, _, _ in
        ClickWatcher.current?.frame(Motor.pressure(contacts, count))
        return 0
    }

    private let motor: Motor
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private var predictor = ClickPredictor()
    private var hushedAt = -1e9
    /// When the warning now in force began.
    private var warnedAt = -1e9
    /// The latest pressure readings, oldest first.
    private var readings = [Float](repeating: 0, count: 8)

    private var presses: UInt32 = 0
    private var releases: UInt32 = 0

    init(motor: Motor) {
        self.motor = motor
        lock.initialize(to: os_unfair_lock())
        _ = next()
        Self.current = self
        motor.startTouchFrames(Self.onFrame)
    }

    func stop() {
        motor.stopTouchFrames(Self.onFrame)
        Self.current = nil
    }

    private func locked<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return body()
    }

    private func frame(_ newPressure: Float?) {
        // Asked anew each time, because a press and its release can both slip by between two looks at the totals.
        let isDown = CGEventSource.buttonState(.hidSystemState, button: .left)
            || CGEventSource.buttonState(.hidSystemState, button: .right)
        locked {
            for i in 1..<readings.count { readings[i - 1] = readings[i] }
            readings[readings.count - 1] = newPressure ?? 0
            guard predictor.read(newPressure, isDown: isDown) else { return }
            let now = nowMS()
            if now - hushedAt > Self.hushTime { warnedAt = now }
            hushedAt = now
        }
    }

    /// How long to stay quiet for a click that then doesn't come, in ms.
    static let hushTime = 60.0

    /// What was known before the click that just happened, for --verbose.
    var story: String {
        locked {
            let now = nowMS()
            let warning = now - hushedAt > Self.hushTime ? "no warning" : "\(Int(now - warnedAt)) ms of warning"
            return warning + ", pressure " + readings.map { "\(Int($0))" }.joined(separator: " ")
        }
    }

    /// When a coming click was last noticed.
    var lastHush: Double { locked { hushedAt } }
    /// Whether a finger is pressing at all, so a click is possible.
    var isTouched: Bool { locked { predictor.pressure > 0 } }

    /// The click since the last call, if any, from macOS's running totals. That needs no permission, and says
    /// nothing about where or what was clicked. A press wins if both happened.
    func next() -> Click? {
        func total(_ types: [CGEventType]) -> UInt32 {
            types.reduce(0) { $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1) }
        }
        let newPresses = total([.leftMouseDown, .rightMouseDown])
        let newReleases = total([.leftMouseUp, .rightMouseUp])
        defer { (presses, releases) = (newPresses, newReleases) }
        let click: Click? = newPresses != presses ? .press : newReleases != releases ? .release : nil
        guard let click else { return nil }
        return isTouched ? click : nil  // otherwise it was another mouse, or a tap that didn't press
    }
}

@available(macOS 14.2, *)
func listen(motor: Motor, style: Style, verbose: Bool) {
    let heard = Heard()
    var output = SystemAudio.defaultOutput()
    var audio = SystemAudio(into: heard, verbose: verbose)
    defer { audio.stop() }

    let wavelength = (Motor.stepsPerMS * 1000 / style.hz).rounded()
    let cycles = max(1, (Motor.maxSteps / wavelength).rounded(.down))
    let chunk = wavelength * cycles / Motor.stepsPerMS

    var swell = Swell(chunk: chunk), buzzing = false
    var next = 0.0
    let clicks = ClickWatcher(motor: motor)
    defer { clicks.stop() }
    var pausedUntil = 0.0
    var buzzEnd = 0.0
    var delays: [Double] = []
    var lastCheck = nowMS(), silentChecks = 0, toldAboutPermission = false
    print("Listening to this Mac's sound. Ctrl-C stops.")

    while stopRequested == 0 {
        let news = heard.take()
        if nowMS() - lastCheck > 1000 {
            lastCheck = nowMS()
            let current = SystemAudio.defaultOutput()
            let deaf = !news.anySound && SystemAudio.isPlaying()
            silentChecks = deaf ? silentChecks + 1 : 0
            if silentChecks == 4 && !toldAboutPermission {
                print(permissionHelp)
                toldAboutPermission = true
            }
            // Start again for new headphones or speakers, and to notice when permission is given.
            if current != output || (silentChecks > 0 && silentChecks % 4 == 0) {
                output = current
                audio.stop()
                audio = SystemAudio(into: heard, verbose: verbose)
            }
        }

        if let click = clicks.next(), buzzing || nowMS() < pausedUntil {
            let silence = nowMS() - buzzEnd
            let story = verbose ? clicks.story : ""
            let hushed = silence >= 0  // the real click had the motor to itself
            if !hushed { motor.click(click == .press ? Feel.press : Feel.release) }
            pausedUntil = nowMS() + Feel.clickPause
            if verbose && silence < 1000 {
                print("\(click == .press ? "press" : "release"): "
                      + (hushed ? "buzz stopped \(Int(silence)) ms before" : "missed, click replayed (\(story))"))
            }
        }
        pausedUntil = max(pausedUntil, clicks.lastHush + ClickWatcher.hushTime)
        if nowMS() < pausedUntil {
            swell.hold(tap: news.tap, surprise: news.surprise, scene: audio.scene)
            usleep(1000)
            next = nowMS()
            continue
        }

        let level = swell.step(tap: news.tap, surprise: news.surprise, buzz: news.buzz, depth: news.depth,
                               scene: audio.scene)
        let strength = min(Player.maxSteadyStrength, level * style.strength * 1.5)

        buzzing = strength >= 0.01
        if !buzzing {
            _ = heard.wake.wait(timeout: .now() + .milliseconds(200))
            while heard.wake.wait(timeout: .now()) == .success {}  // forget wake-ups from while it was awake
            _ = clicks.next()  // the real click was felt
            next = nowMS()
            continue
        }
        // Keep an eye out for clicks between chunks, but only while a finger could be making one.
        let hush = clicks.lastHush
        while clicks.isTouched && nowMS() < next - 1.5 && clicks.lastHush == hush { usleep(1000) }
        if clicks.lastHush != hush { continue }
        wait(until: next, margin: 0.4)
        next = max(next, nowMS() - 1) + chunk
        let sent = nowMS()
        buzzEnd = sent + chunk
        if style.usesSoftPulses {
            motor.softPulse(strength: strength)
        } else {
            motor.tone(wavelength: wavelength, cycles: cycles, strength: strength)
        }
        if news.tapIsNew {
            delays.append(sent - news.tapTime)
            if verbose {
                print(String(format: "hit %.2f: sent to the motor %.1f ms after macOS captured it (%.1f ms of that was delivery)",
                             news.tap, sent - news.tapTime, news.lag))
            }
        }
    }
    if verbose && !delays.isEmpty {
        delays.sort()
        print(String(format: "\n%d hits, capture to motor command: middle %.1f ms, worst %.1f ms. macOS captures late, so the full delay is longer.",
                     delays.count, delays[delays.count / 2], delays.last!))
    }
}
