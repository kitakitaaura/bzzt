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
        /// When the tap's sample was captured, on the same clock as nowMS().
        var tapTime = 0.0
        var tapIsNew = false
        /// How old the newest sample was when macOS delivered it, in ms.
        var lag = 0.0
        var updated = 0.0
        var anySound = false
    }

    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private var news = News()
    let wake = DispatchSemaphore(value: 0)

    init() { lock.initialize(to: os_unfair_lock()) }

    func report(buzz: Float, tap: Detector.Tap?, endTime: Double, rate: Double, sound: Bool) {
        os_unfair_lock_lock(lock)
        news.buzz = buzz
        if let tap {
            news.tap = max(news.tap, tap.strength)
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

    init(into heard: Heard) {
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        description.name = "bzzt"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        check(AudioHardwareCreateProcessTap(description, &tap))

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: format))
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        check(AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
        let rate = format.mSampleRate

        // A tap can only be read through a device, so make a private one that holds nothing else.
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "bzzt",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &device))
        var frames: UInt32 = 128
        address.mSelector = kAudioDevicePropertyBufferFrameSize
        AudioObjectSetPropertyData(device, &address, 0, nil, 4, &frames)  // if refused, only the delay grows

        var detector = Detector(rate: rate)
        check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, input, inputTime, _, _ in
            let buffer = input.pointee.mBuffers
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return }
            let count = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
            let hit = detector.process(data, count: count)
            var sound = false
            for i in 0..<count where data[i] != 0 { sound = true; break }
            let endTime = hostMS(inputTime.pointee.mHostTime) + Double(count) * 1000 / rate
            heard.report(buzz: detector.buzz, tap: hit, endTime: endTime, rate: rate, sound: sound)
        })
        check(AudioDeviceStart(device, callback))
    }

    func stop() {
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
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

let permissionHelp = """
Sound is playing, but macOS is giving bzzt only silence. Allow bzzt under
System Settings > Privacy & Security > Screen & System Audio Recording > System Audio Recording Only.
"""

/// How sound feels. Edit these to retune.
enum Feel {
    /// How strong bass and sudden sounds are, before --strength.
    static let bass = 0.85
    static let hit = 0.6
    /// How gently a swell comes in, in ms. Lower feels more like a tap.
    static let rise = 25.0
    /// How slowly it fades out, in ms.
    static let fade = 110.0
    /// How long a sudden sound lingers when no bass carries it, in ms.
    static let linger = 160.0
    /// How long the buzz stays silent after a click so the click stands out, in ms.
    static let clickPause = 110.0
    /// Played when a click came too suddenly to hush the buzz first. These are Apple's click waveforms: 1...6, 15
    /// or 16.
    static let press: Int32 = 6
    static let release: Int32 = 4
}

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
    private var pressure: Float = 0
    private var hushedAt = -1e9
    private var isDown = false
    /// The pressures at which clicks happen. They depend on the click setting in System Settings, so they are
    /// corrected with every click.
    private var pressPoint: Float = 118
    private var releasePoint: Float = 75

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
        locked {
            let now = newPressure ?? 0
            let change = now - pressure
            pressure = now
            guard newPressure != nil, abs(change) >= 6 else { return }  // a resting finger wavers less than this
            let soon = now + change * 2.5  // about 20 ms ahead
            let coming = isDown ? change < 0 && soon < releasePoint + 10 : change > 0 && soon > pressPoint - 13
            if coming { hushedAt = nowMS() }
        }
    }

    /// When a coming click was last noticed.
    var lastHush: Double { locked { hushedAt } }
    /// Whether a finger is pressing at all, so a click is possible.
    var isTouched: Bool { locked { pressure > 0 } }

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
        return locked {
            if pressure == 0 { return nil }  // another mouse, or a tap that didn't press
            isDown = click == .press
            if click == .press { pressPoint += (min(max(pressure, 40), 250) - pressPoint) * 0.3 }
            if click == .release { releasePoint += (min(max(pressure, 20), 200) - releasePoint) * 0.3 }
            return click
        }
    }
}

@available(macOS 14.2, *)
func listen(motor: Motor, style: Style, verbose: Bool) {
    let heard = Heard()
    var output = SystemAudio.defaultOutput()
    var audio = SystemAudio(into: heard)
    defer { audio.stop() }

    let wavelength = (Motor.stepsPerMS * 1000 / style.hz).rounded()
    let cycles = max(1, (Motor.maxSteps / wavelength).rounded(.down))
    let chunk = wavelength * cycles / Motor.stepsPerMS

    // How far a value moves in one chunk to follow its target over `ms`.
    func step(_ ms: Double) -> Double { 1 - exp(-chunk / ms) }
    let rise = step(Feel.rise), fade = step(Feel.fade), linger = 1 - step(Feel.linger)

    var level = 0.0, hit = 0.0, buzzing = false
    var next = 0.0
    let clicks = ClickWatcher(motor: motor)
    defer { clicks.stop() }
    let hushTime = 60.0  // how long to stay quiet for a click that then doesn't come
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
                audio = SystemAudio(into: heard)
            }
        }

        if let click = clicks.next(), buzzing || nowMS() < pausedUntil {
            let silence = nowMS() - buzzEnd
            let hushed = silence >= 0  // the real click had the motor to itself
            if !hushed { motor.click(click == .press ? Feel.press : Feel.release) }
            pausedUntil = nowMS() + Feel.clickPause
            if verbose && silence < 1000 {
                print("\(click == .press ? "press" : "release"): "
                      + (hushed ? "buzz stopped \(Int(silence)) ms before" : "too sudden, click replayed"))
            }
        }
        pausedUntil = max(pausedUntil, clicks.lastHush + hushTime)
        if nowMS() < pausedUntil {
            hit = max(hit, Double(news.tap))
            level = 0
            usleep(1000)
            next = nowMS()
            continue
        }

        // Everything glides, so nothing strikes: sounds swell in, then fade with the bass.
        hit = max(Double(news.tap), hit * linger)
        let target = max(Double(news.buzz) * Feel.bass, hit * Feel.hit)
        level += (target - level) * (target > level ? rise : fade)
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
        motor.tone(wavelength: wavelength, cycles: cycles, strength: strength)
        if news.tapIsNew {
            delays.append(sent - news.tapTime)
            if verbose {
                print(String(format: "hit %.2f: sent to the motor %.1f ms after the sound (macOS took %.1f ms to deliver it)",
                             news.tap, sent - news.tapTime, news.lag))
            }
        }
    }
    if verbose && !delays.isEmpty {
        delays.sort()
        print(String(format: "\n%d hits, sound to motor command: middle %.1f ms, worst %.1f ms",
                     delays.count, delays[delays.count / 2], delays.last!))
    }
}
