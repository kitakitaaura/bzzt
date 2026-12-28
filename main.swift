// bzzt: iPhone-style vibration on a Mac's Force Touch trackpad.
//
// The motor is driven through MultitouchSupport, a private Apple framework, so every function is looked up
// at run time and a missing one is reported instead of crashing.

import Foundation

// MARK: - Patterns (edit these to retune)

/// How a buzz is played. Ears are far less sensitive to low tones, and a gentler push rattles the glass less.
/// `bzzt tune` plays the alternatives.
struct Style {
    /// How fast the motor shakes, in Hz.
    var hz: Double
    /// 0 to 1.
    var strength: Double
    /// Longest fade at each end of a buzz, in ms. Abrupt edges are heard as clicks.
    var fade: Double
    /// Plays soft pulses in place of Apple's click waveforms, which are meant to be heard.
    var softTaps: Bool
    /// Buzzes with rounded pulses in place of sine tones, which are far noisier. See `Motor.softPulse`.
    var softBuzz: Bool

    static let quiet = Style(hz: 120, strength: 0.44, fade: 60, softTaps: true, softBuzz: true)
    static let loud = Style(hz: 170, strength: 1, fade: 0, softTaps: false, softBuzz: false)

    /// What `bzzt max` plays: sine tones at the speed that was loudest of those measured, 95 to 150 Hz. `Player` holds
    /// buzzes to the most the motor can sustain.
    static let max = Style(hz: 150, strength: 1, fade: 0, softTaps: false, softBuzz: false)

    /// Rounded pulses are only quiet at these speeds. 120 and 130 Hz are the quietest.
    var usesSoftPulses: Bool { softBuzz && (95...150).contains(hz) }
}

/// The soft pulse that stands in for each click preset: (Hz, cycles, strength).
let softClicks: [Int32: (Double, Double, Double)] = [
    1: (150, 1, 0.5), 3: (130, 1, 0.6), 4: (110, 1, 0.8), 6: (100, 2, 1),
]
/// Sharper taps than this are lowered to it when taps are soft.
let softTapMaxHz = 150.0

enum Event {
    /// One of Apple's built-in click waveforms: 1...6, 15 or 16.
    case click(Int32, at: Double)
    /// A short burst of a few whole cycles. A higher Hz feels sharper, a lower one softer.
    case tap(hz: Double, cycles: Double, strength: Double, at: Double)
    /// A sustained vibration at the buzz frequency.
    case buzz(at: Double, ms: Double, strength: Double)
}

struct Pattern {
    let name: String
    let about: String
    let events: [Event]
    /// Time from the start of one repeat to the start of the next, in ms.
    let period: Double
    var repeats = 1
}

let patterns = [
    Pattern(name: "ring", about: "incoming call: long buzz, pause, repeat",
            events: [.buzz(at: 0, ms: 1000, strength: 1)], period: 2000, repeats: 3),
    Pattern(name: "notify", about: "notification: two short buzzes",
            events: [.buzz(at: 0, ms: 180, strength: 1), .buzz(at: 280, ms: 180, strength: 1)], period: 900),
    Pattern(name: "buzz", about: "one plain buzz",
            events: [.buzz(at: 0, ms: 400, strength: 1)], period: 800),
    Pattern(name: "heartbeat", about: "lub-dub, lub-dub",
            events: [.buzz(at: 0, ms: 70, strength: 1), .buzz(at: 190, ms: 90, strength: 0.6)], period: 900, repeats: 4),

    Pattern(name: "success", about: "light tap, then a firm one",
            events: [.click(3, at: 0), .click(6, at: 150)], period: 700),
    Pattern(name: "warning", about: "firm tap, then a light one",
            events: [.click(6, at: 0), .click(3, at: 200)], period: 700),
    Pattern(name: "error", about: "four quick taps",
            events: [.click(4, at: 0), .click(4, at: 90), .click(6, at: 180), .click(3, at: 300)], period: 800),

    Pattern(name: "light", about: "light tap", events: [.click(3, at: 0)], period: 500),
    Pattern(name: "medium", about: "medium tap", events: [.click(4, at: 0)], period: 500),
    Pattern(name: "heavy", about: "heavy tap", events: [.click(6, at: 0)], period: 500),
    Pattern(name: "soft", about: "low, rounded tap",
            events: [.tap(hz: 100, cycles: 2, strength: 0.8, at: 0)], period: 500),
    Pattern(name: "rigid", about: "short, sharp tap",
            events: [.tap(hz: 300, cycles: 2, strength: 1, at: 0)], period: 500),
    Pattern(name: "selection", about: "ticks, like spinning a picker wheel",
            events: (0..<8).map { .click(1, at: Double($0) * 70) }, period: 1000),
]

/// What `bzzt tune` plays: (Hz, strength).
let tuneSteps: [(Double, Double)] = [(110, 0.4), (120, 0.25), (120, 0.3), (120, 0.44), (120, 0.5), (130, 0.3), (130, 0.4),
                                     (130, 0.5), (140, 0.4), (150, 0.4)]

/// One long buzz for `bzzt max`. It isn't in `patterns`, so `demo` doesn't play it.
let maxBuzz = Pattern(name: "max", about: "the loudest buzz bzzt can make, for 3 seconds",
                      events: [.buzz(at: 0, ms: 3000, strength: 1)], period: 3500)

// MARK: - Errors and interruption

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("bzzt: \(message)\n".utf8))
    exit(code)
}

/// Set by Ctrl-C. Buzzes are sent about 10 ms at a time, so the motor stops within one chunk.
nonisolated(unsafe) var stopRequested: sig_atomic_t = 0

/// Runs `body` with stdout and stderr sent to /dev/null.
func silencingOutput(_ body: () -> Void) {
    fflush(stdout)
    let saved = (dup(STDOUT_FILENO), dup(STDERR_FILENO))
    let null = open("/dev/null", O_WRONLY)
    dup2(null, STDOUT_FILENO)
    dup2(null, STDERR_FILENO)
    body()
    fflush(stdout)
    dup2(saved.0, STDOUT_FILENO)
    dup2(saved.1, STDERR_FILENO)
    for descriptor in [saved.0, saved.1, null] { close(descriptor) }
}

// MARK: - Clock

func nowMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

/// Asks for real-time scheduling, as audio programs do, so a busy Mac doesn't interrupt a buzz. If macOS says
/// no, bzzt still works.
func requestRealTime() {
    var timebase = mach_timebase_info_data_t()
    mach_timebase_info(&timebase)
    func ticks(_ ms: Double) -> UInt32 { UInt32(ms * 1e6 * Double(timebase.denom) / Double(timebase.numer)) }
    var policy = thread_time_constraint_policy_data_t(
        period: ticks(10), computation: ticks(5), constraint: ticks(10), preemptible: 1)
    let size = MemoryLayout.size(ofValue: policy) / MemoryLayout<integer_t>.size
    _ = withUnsafeMutablePointer(to: &policy) {
        $0.withMemoryRebound(to: integer_t.self, capacity: size) {
            thread_policy_set(pthread_mach_thread_np(pthread_self()), thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY),
                              $0, mach_msg_type_number_t(size))
        }
    }
}

/// Sleeps until just before the deadline, then spins: a late chunk would leave a gap you can feel in a buzz.
func wait(until deadline: Double, margin: Double = 5) {
    while stopRequested == 0 {
        let left = deadline - nowMS()
        if left <= 0 { return }
        if left > margin { usleep(UInt32(min(left - margin, 20) * 1000)) }
    }
}

// MARK: - Motor

final class Motor {
    typealias Device = UnsafeMutableRawPointer
    typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    typealias GetID = @convention(c) (Device, UnsafeMutablePointer<UInt64>) -> Int32
    typealias IsBuiltIn = @convention(c) (Device) -> Bool
    typealias CreateActuator = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    typealias OpenClose = @convention(c) (CFTypeRef) -> Int32
    typealias PlayPreset = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32
    typealias CreateActuation = @convention(c) (CFDictionary, Int32) -> UnsafeMutableRawPointer?
    typealias PlayActuation = @convention(c) (UnsafeMutableRawPointer, CFTypeRef, UInt32, Float, Float) -> Int32
    typealias FrameCallback = @convention(c) (Device?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    typealias RegisterCallback = @convention(c) (Device, FrameCallback) -> Void
    typealias StartDevice = @convention(c) (Device, Int32) -> Int32
    typealias StopDevice = @convention(c) (Device) -> Int32

    private static let framework = dlopen(
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)

    private static func function<T>(_ name: String, _: T.Type) -> T {
        guard let framework, let symbol = dlsym(framework, name) else {
            fail("this version of macOS has no \(name), which bzzt needs to reach the trackpad.")
        }
        return unsafeBitCast(symbol, to: T.self)
    }

    private let close = function("MTActuatorClose", OpenClose.self)
    private let playPreset = function("MTActuatorActuate", PlayPreset.self)
    private let createActuation = function("MTActuationCreateFromDictionary", CreateActuation.self)
    private let playActuation = function("MTActuationActuate", PlayActuation.self)

    private var devices: CFArray  // keeps `device` alive
    private var device: Device
    private var actuator: CFTypeRef

    init() {
        guard let found = Self.connect() else {
            fail("no trackpad with a haptic motor found. It needs a Force Touch trackpad.")
        }
        (devices, device, actuator) = found
    }

    /// Finds the trackpad again. If it isn't back yet, keeps the old connection.
    func reconnect() {
        guard let found = Self.connect() else { return }
        _ = close(actuator)
        (devices, device, actuator) = found
    }

    /// Opens the built-in trackpad's motor, or a connected Magic Trackpad's if there is no built-in one.
    private static func connect() -> (CFArray, Device, CFTypeRef)? {
        let getID = Self.function("MTDeviceGetDeviceID", GetID.self)
        let isBuiltIn = Self.function("MTDeviceIsBuiltIn", IsBuiltIn.self)
        let createActuator = Self.function("MTActuatorCreateFromDeviceID", CreateActuator.self)
        let open = Self.function("MTActuatorOpen", OpenClose.self)

        guard let list = Self.function("MTDeviceCreateList", CreateList.self)()?.takeRetainedValue() else { return nil }
        let found = (0..<CFArrayGetCount(list))
            .compactMap { CFArrayGetValueAtIndex(list, $0).map(UnsafeMutableRawPointer.init(mutating:)) }
        for candidate in found.filter(isBuiltIn) + found.filter({ !isBuiltIn($0) }) {
            var id: UInt64 = 0
            guard getID(candidate, &id) == 0,
                  let actuator = createActuator(id)?.takeRetainedValue(),
                  open(actuator) == 0 else { continue }
            return (list, candidate, actuator)
        }
        return nil
    }

    func shutDown() { _ = close(actuator) }

    func click(_ preset: Int32) {
        check(playPreset(actuator, preset, 0, 0, 0))
    }

    /// The driver sends a tone's length and wavelength as one byte each, in 1/24 ms steps, and silently cuts
    /// anything longer. So one call lasts at most 10.6 ms, and the lowest tone is about 94 Hz.
    static let stepsPerMS = 24.0
    static let maxSteps = 255.0

    /// Plays whole cycles of a sine tone, each `wavelength` steps long. `strength` stays within 0...1, the
    /// motor's normal range.
    func tone(wavelength: Double, cycles: Double, strength: Double) {
        precondition(wavelength * cycles <= Self.maxSteps, "longer than the motor can play in one call")
        // The driver rounds down, so aim for the middle of the step.
        let ms = (wavelength * cycles + 0.5) / Self.stepsPerMS
        let kHz = Self.stepsPerMS / (wavelength + 0.5)
        let definition: [String: Any] = [
            "BaseWaveform": ["Type": "Gaussian", "Amplitude": 0.0, "DurationMS": ms],
            "Tones": [["Type": "Sine", "Amplitude": 1.0, "DurationMS": ms, "DelayMS": 0.0, "FrequencykHz": kHz]],
        ]
        guard let actuation = createActuation(definition as CFDictionary, 0) else {
            fail("the trackpad rejected a \(kHz * 1000) Hz vibration.")
        }
        let status = playActuation(actuation, actuator, 0, Float(min(1, max(0, strength))), 0)
        Unmanaged<AnyObject>.fromOpaque(actuation).release()
        check(status)
    }

    /// The part of the last soft pulse's strength that was lost to rounding.
    private var leftover = 0.0

    /// Bell pulses have their own scale of whole steps, and past 30 the motor stalls. `mostSoftStrength` reaches it.
    static let mostSoftSteps = 30.0
    static let mostSoftStrength = cbrt(mostSoftSteps / 208)

    /// Plays one rounded pulse, 8 ms long. Send one per wave to make a buzz.
    ///
    /// A sine tone comes out of this motor full of overtones, which the laptop's body amplifies between 200 and
    /// 500 Hz into a harsh, glassy sound. The motor's own bell-shaped pulse has few. Measured with the microphone, it
    /// was 10 to 14 dB quieter to the ear for the same shake.
    func softPulse(strength: Double) {
        // This matches the shake of a sine tone at `strength`.
        let wanted = min(Self.mostSoftSteps, 208 * pow(max(0, strength), 3))
        guard wanted >= 0.5 else { leftover = 0; return }
        // Carrying the rounding over to the next pulse keeps fades smooth.
        let steps = min(Self.mostSoftSteps, max(1, (wanted + leftover).rounded()))
        leftover = min(1, max(-1, wanted + leftover - steps))
        let definition: [String: Any] = [
            "BaseWaveform": ["Type": "Gaussian", "Amplitude": steps, "DurationMS": 8.0],
            "Tones": [[String: Any]](),
        ]
        guard let actuation = createActuation(definition as CFDictionary, 0) else {
            fail("the trackpad rejected a soft pulse.")
        }
        let status = playActuation(actuation, actuator, 0, 1, 0)
        Unmanaged<AnyObject>.fromOpaque(actuation).release()
        check(status)
    }

    private func check(_ status: Int32) {
        if status != 0 { fail(String(format: "the trackpad motor returned error 0x%08x.", UInt32(bitPattern: status))) }
    }

    // MARK: Touch

    nonisolated(unsafe) private static var touching: sig_atomic_t = 0

    /// Calls `callback` about 120 times a second while fingers are on the trackpad, on another thread.
    func startTouchFrames(_ callback: FrameCallback) {
        Self.function("MTRegisterContactFrameCallback", RegisterCallback.self)(device, callback)
        let start = Self.function("MTDeviceStart", StartDevice.self)
        // The framework prints a line about the trackpad's model when it starts.
        silencingOutput { _ = start(device, 0); usleep(200_000) }
    }

    func stopTouchFrames(_ callback: FrameCallback) {
        Self.function("MTUnregisterContactFrameCallback", RegisterCallback.self)(device, callback)
        _ = Self.function("MTDeviceStop", StopDevice.self)(device)
    }

    /// The pressure of the hardest-pressing finger in a touch frame, or nil if none is on the glass.
    static func pressure(_ contacts: UnsafeMutableRawPointer?, _ count: Int32) -> Float? {
        guard let contacts, count > 0 else { return nil }
        var hardest: Float?
        for i in 0..<Int(count) {
            // Each contact is a 96-byte record with its state at byte 20 and its pressure at byte 52. States 3 to 5
            // are a finger on the glass; 1 and 2 are one hovering above it, and 6 and 7 are one leaving.
            guard (3...5).contains(contacts.load(fromByteOffset: i * 96 + 20, as: Int32.self)) else { continue }
            hardest = max(hardest ?? 0, contacts.load(fromByteOffset: i * 96 + 52, as: Float.self))
        }
        return hardest
    }

    /// Waits until a finger is on the trackpad. Returns false on timeout or Ctrl-C.
    func waitForTouch(seconds: Double) -> Bool {
        let callback: FrameCallback = { _, contacts, count, _, _ in
            Motor.touching = Motor.pressure(contacts, count) == nil ? 0 : 1
            return 0
        }
        Self.touching = 0
        startTouchFrames(callback)
        defer { stopTouchFrames(callback) }
        let deadline = nowMS() + seconds * 1000
        while Self.touching == 0 && stopRequested == 0 && nowMS() < deadline { usleep(5000) }
        return Self.touching != 0
    }
}

// MARK: - Playing

struct Player {
    /// Above this the motor stalls during a buzz, and the pauses feel like rattling. Short taps are fine.
    static let maxSteadyStrength = 0.75

    let motor: Motor
    var style: Style

    /// Keeps the motor moving by sending as many whole cycles as fit in one call, back to back. Whole cycles
    /// start and end at zero, so the joins are smooth.
    func vibrate(hz: Double, from start: Double, ms: Double, fade: Double, strength level: Double, soft: Bool = false) {
        let wavelength = (Motor.stepsPerMS * 1000 / hz).rounded()
        let cycles = max(1, (Motor.maxSteps / wavelength).rounded(.down))
        let chunk = wavelength * cycles / Motor.stepsPerMS
        let count = max(1, Int((ms / chunk).rounded()))
        let fadeChunks = min(fade, ms / 3) / chunk
        for index in 0..<count {
            wait(until: start + Double(index) * chunk)
            if stopRequested != 0 { return }
            let edge = Double(min(index, count - 1 - index)) + 0.5
            let envelope = min(1, edge / max(fadeChunks, 0.5))
            if soft {
                motor.softPulse(strength: level * envelope)
            } else {
                motor.tone(wavelength: wavelength, cycles: cycles, strength: level * envelope)
            }
        }
        wait(until: start + Double(count) * chunk)
    }

    func buzz(from start: Double, ms: Double, strength level: Double) {
        vibrate(hz: style.hz, from: start, ms: ms, fade: style.fade,
                strength: min(level * style.strength, Self.maxSteadyStrength), soft: style.usesSoftPulses)
    }

    func tap(hz: Double, cycles: Double, strength level: Double) {
        let hz = style.softTaps ? min(hz, softTapMaxHz) : hz
        vibrate(hz: hz, from: nowMS(), ms: cycles * 1000 / hz, fade: 0, strength: level * style.strength)
    }

    func click(_ preset: Int32) {
        if style.softTaps, let (hz, cycles, level) = softClicks[preset] {
            tap(hz: hz, cycles: cycles, strength: level)
        } else {
            motor.click(preset)
        }
    }

    func play(_ pattern: Pattern, repeats: Int? = nil) {
        let count = repeats ?? pattern.repeats
        let start = nowMS()
        for round in 0..<count {
            let base = start + Double(round) * pattern.period
            for event in pattern.events {
                switch event {
                case .click(let preset, let at):
                    wait(until: base + at)
                    if stopRequested != 0 { return }
                    click(preset)
                case .tap(let hz, let cycles, let level, let at):
                    wait(until: base + at)
                    if stopRequested != 0 { return }
                    tap(hz: hz, cycles: cycles, strength: level)
                case .buzz(let at, let ms, let level):
                    buzz(from: base + at, ms: ms, strength: level)
                }
                if stopRequested != 0 { return }
            }
            if round < count - 1 { wait(until: base + pattern.period) }
        }
    }
}

// MARK: - Command line

func padded(_ name: String) -> String { name.padding(toLength: 11, withPad: " ", startingAt: 0) }

let help = """
usage: bzzt [pattern] [options]

\(patterns.map { "  \(padded($0.name))\($0.about)" }.joined(separator: "\n"))

  \(padded("demo"))every pattern in turn
  \(padded(maxBuzz.name))\(maxBuzz.about)
  \(padded("tune"))the same buzz at several settings, to find the one you like

  \(padded("listen"))vibrate along with whatever the Mac is playing, until Ctrl-C:
             bass and sudden sounds swell in, then fade

while listen runs, from its menu bar icon or any window:
  \(padded("pause"))stop listening; "pause 30" does it for 30 minutes
  \(padded("resume"))listen again
  \(padded("strength"))show how strong it is; "strength 0.3" changes it, and
             "strength default" sets it back
  \(padded("status"))show whether it is running or paused

options:
  --now            don't wait for a finger on the trackpad; with listen, vibrate
                   even when no finger is there
  --loud           stronger and noisier: higher, no fades, Apple's click waveforms
  --hz N           buzz frequency, 95 to 400; quietest at 120 and 130 (default \(Int(Style.quiet.hz)), or \(Int(Style.loud.hz)) with --loud)
  --strength N     strength, 0 to 1 (default \(Style.quiet.strength), or 1 with --loud);
                   buzzes stop getting stronger at 0.5, or 0.75 with --loud, and
                   Apple's clicks ignore it
  --repeat N       play the pattern N times
  --verbose        with listen, print each sudden sound and its delay
  -h, --help       show this help

With no pattern, bzzt plays "ring". Keep a finger resting on the trackpad to feel it.
"""

/// Commands that steer a running `listen`. See control.swift.
let controls = ["pause", "strength", "resume", "status"]
var command: String?
var controlValue: String?
var isLoud = false
var waitForFinger = true
var style = Style.quiet
var hz: Double?
var strength: Double?
var repeats: Int?
var verbose = false

var arguments = Array(CommandLine.arguments.dropFirst())
func number(for option: String, in range: ClosedRange<Double>) -> Double {
    guard !arguments.isEmpty, let value = Double(arguments.removeFirst()), range.contains(value) else {
        fail("\(option) needs a number from \(range.lowerBound.formatted()) to \(range.upperBound.formatted()).", code: 64)
    }
    return value
}
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "-h", "--help": print(help); exit(0)
    case "--now": waitForFinger = false
    case "--loud": (style, isLoud) = (.loud, true)
    case "--verbose": verbose = true
    case "--hz": hz = number(for: argument, in: 95...400)
    case "--strength": strength = number(for: argument, in: 0...1)
    case "--repeat": repeats = Int(number(for: argument, in: 1...100))
    default:
        if argument.hasPrefix("-") { fail("unknown option \(argument). See bzzt --help.", code: 64) }
        if let command, controls.contains(command), controlValue == nil {
            controlValue = argument
            continue
        }
        if command != nil { fail("only one pattern at a time. See bzzt --help.", code: 64) }
        command = argument
    }
}

let name = command ?? "ring"
if controls.contains(name) {
    control(name, controlValue)
    exit(0)
}
let chosen = (patterns + [maxBuzz]).first { $0.name == name }
if name == maxBuzz.name { style = .max }
if chosen == nil && !["demo", "tune", "listen"].contains(name) {
    fail("no pattern called \"\(name)\". See bzzt --help.", code: 64)
}

setvbuf(stdout, nil, _IOLBF, 0)
for signalNumber in [SIGINT, SIGTERM, SIGHUP] { signal(signalNumber) { _ in stopRequested = 1 } }

if name == "listen" {
    becomeOwnProgram()
    ListenerLock.take()
}

let motor = Motor()
style.hz = hz ?? style.hz
style.strength = strength ?? style.strength
let player = Player(motor: motor, style: style)

if waitForFinger && name != "listen" {
    print("Rest a finger on the trackpad...")
    if !motor.waitForTouch(seconds: 30) {
        motor.shutDown()
        if stopRequested != 0 { exit(130) }
        fail("no finger on the trackpad after 30 seconds. Use --now to skip the wait.")
    }
    // Lets the finger settle, so the first tap isn't lost in the landing.
    wait(until: nowMS() + 350)
}

/// Closes the motor and ends the program.
func finish() -> Never {
    // Closing the motor straight after a tap could cut the tap short.
    wait(until: nowMS() + 80)
    motor.shutDown()
    exit(stopRequested != 0 && !quitChosen ? 130 : 0)
}

if name != "listen" { requestRealTime() }
switch name {
case "demo":
    for pattern in patterns where stopRequested == 0 {
        print("  \(padded(pattern.name))\(pattern.about)")
        player.play(pattern, repeats: repeats ?? min(pattern.repeats, 2))
        wait(until: nowMS() + 900)
    }
case "listen":
    if #available(macOS 14.2, *) {
        let followsSettings = strength == nil && !isLoud
        MainActor.assumeIsolated {
            withMenuBar(fixedStrength: followsSettings ? nil : style.strength) {
                requestRealTime()
                listen(motor: motor, style: style, followsSettings: followsSettings, needsFinger: waitForFinger,
                       verbose: verbose)
                finish()
            }
        }
    } else {
        motor.shutDown()
        fail("listen needs macOS 14.2 or later.")
    }
case "tune":
    for (hz, strength) in tuneSteps where stopRequested == 0 {
        print("  --hz \(Int(hz)) --strength \(strength)")
        var trial = player
        trial.style.hz = hz
        trial.style.strength = strength
        trial.buzz(from: nowMS(), ms: 1000, strength: 1)
        wait(until: nowMS() + 800)
    }
    if stopRequested == 0 { print("Use your favourite's options, or set them in Style.quiet in main.swift.") }
default:
    player.play(chosen!, repeats: repeats)
}

finish()
