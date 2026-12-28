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

    static let quiet = Style(hz: 80, strength: 0.5, fade: 60, softTaps: true)
    static let loud = Style(hz: 170, strength: 1, fade: 0, softTaps: false)
}

/// The soft pulse that stands in for each click preset: (Hz, cycles, strength).
let softClicks: [Int32: (Double, Double, Double)] = [
    1: (120, 1, 0.5), 3: (100, 1, 0.6), 4: (90, 1, 0.8), 6: (80, 1.5, 1),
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
let tuneSteps: [(Double, Double)] = [(50, 0.5), (50, 1), (65, 0.5), (65, 1), (80, 0.25), (80, 0.5), (80, 1),
                 (110, 0.25), (110, 0.5), (170, 0.15), (170, 0.3)]

// MARK: - Errors and interruption

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("bzzt: \(message)\n".utf8))
    exit(code)
}

/// Set by Ctrl-C. Buzzes are sent in chunks of about 40 ms, so the motor stops within one chunk.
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

/// Sleeps until just before the deadline, then spins: a late chunk would leave a gap you can feel in a buzz.
func wait(until deadline: Double) {
    let margin = 5.0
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

    private let devices: CFArray  // keeps `device` alive
    private let device: Device
    private let actuator: CFTypeRef

    /// Opens the built-in trackpad's motor, or a connected Magic Trackpad's if there is no built-in one.
    init() {
        let getID = Self.function("MTDeviceGetDeviceID", GetID.self)
        let isBuiltIn = Self.function("MTDeviceIsBuiltIn", IsBuiltIn.self)
        let createActuator = Self.function("MTActuatorCreateFromDeviceID", CreateActuator.self)
        let open = Self.function("MTActuatorOpen", OpenClose.self)

        guard let list = Self.function("MTDeviceCreateList", CreateList.self)()?.takeRetainedValue() else {
            fail("no trackpad found.")
        }
        let found = (0..<CFArrayGetCount(list))
            .compactMap { CFArrayGetValueAtIndex(list, $0).map(UnsafeMutableRawPointer.init(mutating:)) }
        for candidate in found.filter(isBuiltIn) + found.filter({ !isBuiltIn($0) }) {
            var id: UInt64 = 0
            guard getID(candidate, &id) == 0,
                  let actuator = createActuator(id)?.takeRetainedValue(),
                  open(actuator) == 0 else { continue }
            devices = list
            device = candidate
            self.actuator = actuator
            return
        }
        fail("no trackpad with a haptic motor found. It needs a Force Touch trackpad.")
    }

    func shutDown() { _ = close(actuator) }

    func click(_ preset: Int32) {
        check(playPreset(actuator, preset, 0, 0, 0))
    }

    /// Plays one sine tone. `strength` stays within 0...1, the motor's normal range.
    func tone(hz: Double, ms: Double, strength: Double) {
        let definition: [String: Any] = [
            "BaseWaveform": ["Type": "Gaussian", "Amplitude": 0.0, "DurationMS": ms],
            "Tones": [["Type": "Sine", "Amplitude": 1.0, "DurationMS": ms, "DelayMS": 0.0, "FrequencykHz": hz / 1000]],
        ]
        guard let actuation = createActuation(definition as CFDictionary, 0) else {
            fail("the trackpad rejected a \(hz) Hz vibration.")
        }
        let status = playActuation(actuation, actuator, 0, Float(min(1, max(0, strength))), 0)
        Unmanaged<AnyObject>.fromOpaque(actuation).release()
        check(status)
    }

    private func check(_ status: Int32) {
        if status != 0 { fail(String(format: "the trackpad motor returned error 0x%08x.", UInt32(bitPattern: status))) }
    }

    // MARK: Touch

    nonisolated(unsafe) private static var touching: sig_atomic_t = 0

    /// Waits until a finger is on the trackpad. Returns false on timeout or Ctrl-C.
    func waitForTouch(seconds: Double) -> Bool {
        let register = Self.function("MTRegisterContactFrameCallback", RegisterCallback.self)
        let unregister = Self.function("MTUnregisterContactFrameCallback", RegisterCallback.self)
        let start = Self.function("MTDeviceStart", StartDevice.self)
        let stop = Self.function("MTDeviceStop", StopDevice.self)
        // Each contact is a 96-byte record with its state at byte 20. States 3 to 5 are a finger on the
        // glass; 1 and 2 are one hovering above it, and 6 and 7 are one leaving.
        let callback: FrameCallback = { _, contacts, count, _, _ in
            guard let contacts, count > 0 else { Motor.touching = 0; return 0 }
            let isDown = (0..<Int(count)).contains {
                (3...5).contains(contacts.load(fromByteOffset: $0 * 96 + 20, as: Int32.self))
            }
            Motor.touching = isDown ? 1 : 0
            return 0
        }
        Self.touching = 0
        register(device, callback)
        // The framework prints a line about the trackpad's model when it starts.
        silencingOutput { _ = start(device, 0); usleep(200_000) }
        defer {
            unregister(device, callback)
            _ = stop(device)
        }
        let deadline = nowMS() + seconds * 1000
        while Self.touching == 0 && stopRequested == 0 && nowMS() < deadline { usleep(5000) }
        return Self.touching != 0
    }
}

// MARK: - Playing

struct Player {
    let motor: Motor
    var style: Style

    /// The motor gets about 40 ms at a time, or one cycle at a time during a fade. Chunks are always whole
    /// cycles, so they join at zero.
    func buzz(from start: Double, ms: Double, strength level: Double) {
        let cycle = 1000 / style.hz
        let total = max(1, (ms / cycle).rounded())
        let fadeCycles = (min(style.fade, ms / 3) / cycle).rounded()
        let steadyCycles = max(1, (40 / cycle).rounded())
        var done = 0.0
        while done < total {
            let at = start + done * cycle
            wait(until: at)
            if stopRequested != 0 { return }
            let edge = min(done, total - done - 1)
            let fading = edge < fadeCycles
            let cycles = fading ? 1 : min(steadyCycles, total - fadeCycles - done)
            let envelope = fading ? (edge + 1) / (fadeCycles + 1) : 1
            motor.tone(hz: style.hz, ms: cycles * cycle, strength: level * envelope * style.strength)
            done += cycles
        }
        wait(until: start + total * cycle)
    }

    func tap(hz: Double, cycles: Double, strength level: Double) {
        let hz = style.softTaps ? min(hz, softTapMaxHz) : hz
        motor.tone(hz: hz, ms: cycles * 1000 / hz, strength: level * style.strength)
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
  \(padded("tune"))the same buzz at several settings, to find the one you like

options:
  --now            don't wait for a finger on the trackpad
  --loud           stronger and noisier: full strength, no fades, Apple's click waveforms
  --hz N           buzz frequency, 40 to 400 (default \(Int(Style.quiet.hz)), or \(Int(Style.loud.hz)) with --loud)
  --strength N     strength, 0 to 1 (default \(Style.quiet.strength), or 1 with --loud; Apple's clicks ignore it)
  --repeat N       play the pattern N times
  -h, --help       show this help

With no pattern, bzzt plays "ring". Keep a finger resting on the trackpad to feel it.
"""

var command: String?
var waitForFinger = true
var style = Style.quiet
var hz: Double?
var strength: Double?
var repeats: Int?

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
    case "--loud": style = .loud
    case "--hz": hz = number(for: argument, in: 40...400)
    case "--strength": strength = number(for: argument, in: 0...1)
    case "--repeat": repeats = Int(number(for: argument, in: 1...100))
    default:
        if argument.hasPrefix("-") { fail("unknown option \(argument). See bzzt --help.", code: 64) }
        if command != nil { fail("only one pattern at a time. See bzzt --help.", code: 64) }
        command = argument
    }
}

let name = command ?? "ring"
let chosen = patterns.first { $0.name == name }
if chosen == nil && name != "demo" && name != "tune" {
    fail("no pattern called \"\(name)\". See bzzt --help.", code: 64)
}

setvbuf(stdout, nil, _IOLBF, 0)
for signalNumber in [SIGINT, SIGTERM, SIGHUP] { signal(signalNumber) { _ in stopRequested = 1 } }

let motor = Motor()
style.hz = hz ?? style.hz
style.strength = strength ?? style.strength
let player = Player(motor: motor, style: style)

if waitForFinger {
    print("Rest a finger on the trackpad...")
    if !motor.waitForTouch(seconds: 30) {
        motor.shutDown()
        if stopRequested != 0 { exit(130) }
        fail("no finger on the trackpad after 30 seconds. Use --now to skip the wait.")
    }
    // Lets the finger settle, so the first tap isn't lost in the landing.
    wait(until: nowMS() + 350)
}

switch name {
case "demo":
    for pattern in patterns where stopRequested == 0 {
        print("  \(padded(pattern.name))\(pattern.about)")
        player.play(pattern, repeats: repeats ?? min(pattern.repeats, 2))
        wait(until: nowMS() + 900)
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
    if stopRequested == 0 { print("Use your favourite's options, or set them in Style.quiet in bzzt.swift.") }
default:
    player.play(chosen!, repeats: repeats)
}

// Closing the motor straight after a tap could cut the tap short.
wait(until: nowMS() + 80)
motor.shutDown()
exit(stopRequested != 0 ? 130 : 0)
