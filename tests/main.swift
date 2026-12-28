// Runs the detector on made-up sounds, and on any audio files given as arguments. Also checks how recognised sounds
// change the feel. Moves no motor.

import AVFoundation
import SoundAnalysis

func nowMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

let rate = 48000.0
var failures = 0

struct Result { var taps: [Double] = []; var strengths: [Float] = []; var buzzMS = 0.0; var buzzStarts = 0; var peakBuzz: Float = 0 }

func run(_ samples: [Float], rate: Double = rate) -> Result {
    var detector = Detector(rate: rate), result = Result(), wasBuzzing = false
    samples.withUnsafeBufferPointer { all in
        for start in stride(from: 0, to: all.count - 127, by: 128) {
            if let tap = detector.process(all.baseAddress! + start, count: 128) {
                if tap.isNew {
                    result.taps.append(Double(start + 127 - tap.age) / rate)
                    result.strengths.append(tap.strength)
                } else {
                    result.strengths[result.strengths.count - 1] = tap.strength
                }
            }
            if detector.buzz > 0 {
                result.buzzMS += 128_000 / rate
                if !wasBuzzing { result.buzzStarts += 1 }
            }
            wasBuzzing = detector.buzz > 0
            result.peakBuzz = max(result.peakBuzz, detector.buzz)
        }
    }
    return result
}

func check(_ name: String, _ samples: [Float], _ expected: String, _ passes: (Result) -> Bool) {
    let r = run(samples), ok = passes(r)
    if !ok { failures += 1 }
    print("\(ok ? "ok  " : "FAIL") \(name): \(r.taps.count) taps, \(r.buzzStarts) buzzes for \(Int(r.buzzMS)) ms (want \(expected))")
}

func make(_ seconds: Double, _ f: (Double) -> Double) -> [Float] {
    (0..<Int(seconds * rate)).map { Float(f(Double($0) / rate)) }
}
func kick(_ t: Double) -> Double { t < 0 ? 0 : sin(2 * .pi * (55 * t + 3 * (1 - exp(-t / 0.02)))) * exp(-t / 0.08) }
var generator = SystemRandomNumberGenerator()
func noise() -> Double { Double.random(in: -1...1, using: &generator) }

// Two kicks a second for 8 seconds.
let kicks = make(8) { 0.8 * kick($0.truncatingRemainder(dividingBy: 0.5)) }
let onTime: (Result) -> Bool = { r in
    r.taps.count == 16 && r.taps.enumerated().allSatisfy { abs($1 - Double($0) * 0.5) < 0.01 }
        && r.strengths.allSatisfy { $0 > 0.7 }
}
check("kicks", kicks, "16 strong taps within 10 ms", onTime)
check("kicks, 30 dB quieter", kicks.map { $0 * 0.0316 }, "16 strong taps within 10 ms", onTime)
let chord = make(8) { t in
    let a = sin(2 * .pi * 220 * t), b = sin(2 * .pi * 277 * t), c = sin(2 * .pi * 330 * t)
    return 0.07 * (a + b + c)
}
check("kicks over a chord", zip(kicks, chord).map { $0 + $1 }, "16 or 17 taps") { (16...17).contains($0.taps.count) }
check("loud and soft kicks", make(8) { t in
    (Int(t / 0.5) % 2 == 0 ? 0.8 : 0.3) * kick(t.truncatingRemainder(dividingBy: 0.5))
}, "16 taps, every second one softer") { r in
    r.taps.count == 16 && r.strengths.enumerated().allSatisfy { $0 % 2 == 0 ? $1 > 0.7 : $1 < 0.55 }
}
check("steady 50 Hz", make(5) { 0.5 * sin(2 * .pi * 50 * $0) }, "at most 1 tap, one unbroken buzz") {
    $0.taps.count <= 1 && $0.buzzStarts == 1 && $0.buzzMS > 4900
}
check("steady noise", make(5) { _ in 0.3 * noise() }, "at most 1 tap, no buzz") { $0.taps.count <= 1 && $0.buzzStarts == 0 }
check("steady 1 kHz", make(5) { 0.5 * sin(2 * .pi * 1000 * $0) }, "at most 1 tap, no buzz") {
    $0.taps.count <= 1 && $0.buzzMS < 50
}
check("gunshots", make(6) { t in
    let s = t.truncatingRemainder(dividingBy: 1); return s < 0.3 ? 0.9 * noise() * exp(-s / 0.05) : 0.005 * noise()
}, "6 taps") { $0.taps.count == 6 }
check("silence", make(3) { _ in 0 }, "nothing") { $0.taps.isEmpty && $0.buzzMS == 0 }
check("faint hiss", make(3) { _ in 0.0005 * noise() }, "nothing") { $0.taps.isEmpty && $0.buzzMS == 0 }

func expect(_ name: String, _ passes: Bool) {
    if !passes { failures += 1 }
    print("\(passes ? "ok  " : "FAIL") \(name)")
}

// When each kick began, in seconds, at the rate `listen` runs at.
func kickTimes(_ seconds: Double, _ f: (Double) -> Double) -> [Double] {
    let rate = 192_000.0
    var detector = Detector(rate: rate), times: [Double] = [], wasKick = false
    let samples = (0..<Int(seconds * rate)).map { Float(f(Double($0) / rate)) }
    samples.withUnsafeBufferPointer { all in
        for start in stride(from: 0, to: all.count - 255, by: 256) {
            _ = detector.process(all.baseAddress! + start, count: 256)
            let isKick = detector.kick > (wasKick ? 0 : 0.5)
            if isKick && !wasKick { times.append(Double(start + 256) / rate) }
            wasKick = isKick
        }
    }
    return times
}
// Two kicks a second, the first after a second.
func beat(_ t: Double) -> Double { t < 1 ? 0 : 0.5 * kick(t.truncatingRemainder(dividingBy: 0.5)) }
func isOnBeat(_ times: [Double], within late: Double = 0.03) -> Bool {
    times.count == 10 && times.enumerated().allSatisfy { (0...late).contains($1 - 1 - Double($0) * 0.5) }
}
expect("kicks are found within 30 ms", isOnBeat(kickTimes(6, beat)))
let held = kickTimes(6) { 0.25 * sin(2 * .pi * 48 * $0) + beat($0) }
// This note cancels the start of each kick, so it takes a little longer.
expect("each kick over a held bass note is found once", isOnBeat(held.filter { $0 > 0.9 }, within: 0.05))
expect("held bass notes are no kicks once they have begun",
       [32.0, 41, 50, 65, 80].allSatisfy { hz in kickTimes(4) { 0.5 * sin(2 * .pi * hz * $0) }.allSatisfy { $0 < 0.1 } })
expect("claps and hiss are no kicks", kickTimes(4) { t in 0.5 * noise() * exp(-t.truncatingRemainder(dividingBy: 0.5) / 0.03) }.isEmpty)

// The swell of one hit under a scene, in 8.3 ms steps.
func swell(_ scene: Scene, depth: Float = 0) -> [Double] {
    var swell = Swell(chunk: 200.0 / 24)
    return (0..<120).map {
        swell.step(tap: $0 == 0 ? 1 : 0, buzz: 0, depth: depth, scene: scene)
    }
}
let usual = swell(Scene()), sharp = swell(Scene(action: .bang)), deep = swell(Scene(action: .bang), depth: 0.8)
let thunder = swell(Scene(action: .thunder)), glass = swell(Scene(action: .glass))
expect("every hit starts the same way", [sharp, deep, thunder, glass].allSatisfy { $0.prefix(5) == usual.prefix(5) })
expect("glass and sharp bangs end sooner, deep bangs and thunder later",
       glass.reduce(0, +) < sharp.reduce(0, +) && sharp.reduce(0, +) < usual.reduce(0, +)
           && usual.reduce(0, +) < deep.reduce(0, +) && deep.reduce(0, +) < thunder.reduce(0, +))
// One hit, then `ms` with no finger there, then what is still felt when it comes back.
func after(_ ms: Double, _ scene: Scene) -> Double {
    var swell = Swell(chunk: 200.0 / 24)
    for step in 0..<6 { _ = swell.step(tap: step == 0 ? 1 : 0, buzz: 0, depth: 0, scene: scene) }
    swell.skip(ms: ms, scene: scene, depth: 0)
    return (0..<6).map { _ in swell.step(tap: 0, buzz: 0, depth: 0, scene: scene) }.max()!
}
expect("thunder is still rolling after a short lift of the finger, a normal hit is over after a long one",
       after(300, Scene(action: .thunder)) > 0.2 && after(1000, Scene()) < 0.01)

// The built-in speakers' curve, from the volume in percent.
func share(_ percent: Double) -> Double { Feel.share(volume: -63.5 * (1 - (percent / 100).squareRoot())) }
expect("the strength follows the volume partway: 0.44 at 65%, less below, a little more above",
       abs(share(65) - 1) < 0.01 && (0.6...0.67).contains(share(19)) && (1.2...1.3).contains(share(100)))
expect("it drops off fast at low volume, without a jump, and is nothing when muted",
       (0.43...0.48).contains(share(12.5)) && share(6.25) < 0.32 && abs(share(18.6) - share(18.9)) < 0.02
           && Feel.share(volume: -.infinity) == 0)

// Bass at a steady level with one kick in it: how strong it is just before, at its strongest, and after the kick.
func kickSwell(bass: Float, limit: Double) -> (before: Double, peak: Double, after: Double) {
    var swell = Swell(chunk: 200.0 / 24)
    let levels = (0..<120).map {
        swell.step(tap: 0, buzz: bass, kick: (60..<66).contains($0) ? 1 : 0, depth: 1, scene: Scene(), limit: limit)
    }
    return (levels[59], levels[60..<75].max()!, levels[100])
}
let alone = kickSwell(bass: 0, limit: 1), over = kickSwell(bass: 0.6, limit: 1), loud = kickSwell(bass: 1, limit: 0.5)
expect("a kick is felt alone and over bass", alone.peak > 0.5 && over.peak > over.before + 0.05 && over.after < over.before)
expect("when bass already has the motor at its limit, it makes room after a kick", loud.before > 0.5 && loud.after < 0.42)

func track(_ steps: [[(String, Double)]]) -> Scene {
    var tracker = SceneTracker()
    for step in steps { tracker.update(Scores(step)) }
    return tracker.scene
}
let quiet = [("silence", 0.9), ("music", 0.34)]
expect("a bang is remembered, then forgotten",
       track([[("gunshot_gunfire", 0.8)]] + Array(repeating: quiet, count: 10)).action == .bang
           && track([[("gunshot_gunfire", 0.8)]] + Array(repeating: quiet, count: 20)).action == nil)
expect("drums that sound a little like shots stay music",
       track([[("music", 0.9), ("gunshot_gunfire", 0.4)]]) == Scene())
let song = [("music", 0.9)]
expect("music counts after a second, survives a short break, and ends",
       !track(Array(repeating: song, count: 4)).isMusic && track(Array(repeating: song, count: 5)).isMusic
           && track(Array(repeating: song, count: 20) + Array(repeating: quiet, count: 8)).isMusic
           && !track(Array(repeating: song, count: 20) + Array(repeating: quiet, count: 10)).isMusic)
expect("talking changes nothing", track(Array(repeating: [("speech", 0.9), ("shout", 0.6)], count: 10)) == Scene())

// A press that rises by `step` each reading, from a resting finger to a click at 124. Returns the readings of warning.
func warning(_ step: Float, _ predictor: ClickPredictor = ClickPredictor()) -> Int {
    var predictor = predictor, pressure: Float = 30, first: Int?, reading = 0
    for _ in 0..<10 { _ = predictor.read(pressure, isDown: false) }
    while pressure < 124 {
        pressure += step
        reading += 1
        if pressure < 124 && predictor.read(pressure, isDown: false) && first == nil { first = reading }
    }
    return first.map { reading - $0 } ?? 0
}
expect("slow, normal and quick presses are seen at least 2 readings ahead",
       stride(from: Float(3), through: 30, by: 1).allSatisfy { warning($0) >= 2 })
var hardened = ClickPredictor()
for _ in 0..<10 {
    _ = hardened.read(240, isDown: false)
    _ = hardened.read(240, isDown: true)
    _ = hardened.read(70, isDown: true)
    _ = hardened.read(70, isDown: false)
}
expect("a light press is still seen after ten hard ones", warning(5, hardened) >= 2)
var stab = ClickPredictor()
expect("a quick stab recorded from a real miss is seen in time",
       [32, 35, 38, 49, 58, 99].map { stab.read($0, isDown: false) }.last!)
var resting = ClickPredictor()
expect("a resting or sliding finger isn't a click",
       ([0, 11, 22] + (0..<200).map { 30 + Float($0 % 3) * 2 }).allSatisfy { !resting.read($0, isDown: false) })

let labels = Scores.bangs.union(Scores.thunders).union(Scores.glasses).union(Scores.musics)
let known = Set(try SNClassifySoundRequest(classifierIdentifier: .version1).knownClassifications)
expect("macOS knows every label", labels.isSubset(of: known))

for path in CommandLine.arguments.dropFirst() {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
    try file.read(into: buffer)
    let r = run(Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))),
                rate: file.processingFormat.sampleRate)
    let seconds = Double(buffer.frameLength) / file.processingFormat.sampleRate
    print(String(format: "     %@: %.1f s, %.1f taps/s, buzzing %.0f%%, strongest %.2f", (path as NSString).lastPathComponent,
                 seconds, Double(r.taps.count) / seconds, r.buzzMS / seconds / 10, r.peakBuzz))
}
exit(failures == 0 ? 0 : 1)
