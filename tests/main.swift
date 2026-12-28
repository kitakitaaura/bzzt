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

// The swell of one hit under a scene, in 8.3 ms steps.
func swell(_ scene: Scene, depth: Float = 0, surprise: Float = 5) -> [Double] {
    var swell = Swell(chunk: 200.0 / 24)
    return (0..<120).map {
        swell.step(tap: $0 == 0 ? 1 : 0, surprise: $0 == 0 ? surprise : 0, buzz: 0, depth: depth, scene: scene)
    }
}
let usual = swell(Scene()), sharp = swell(Scene(action: .bang)), deep = swell(Scene(action: .bang), depth: 0.8)
let thunder = swell(Scene(action: .thunder)), glass = swell(Scene(action: .glass))
expect("every hit starts the same way", [sharp, deep, thunder, glass].allSatisfy { $0.prefix(5) == usual.prefix(5) })
expect("glass and sharp bangs end sooner, deep bangs and thunder later",
       glass.reduce(0, +) < sharp.reduce(0, +) && sharp.reduce(0, +) < usual.reduce(0, +)
           && usual.reduce(0, +) < deep.reduce(0, +) && deep.reduce(0, +) < thunder.reduce(0, +))
expect("talking keeps it still", swell(Scene(talking: true), surprise: 0.96).allSatisfy { $0 == 0 })
expect("a jolt comes through talking", swell(Scene(talking: true), surprise: 2).max()! > 0.3)

var rumble = Swell(chunk: 200.0 / 24), steady = rumble
let overTalk = Scene(action: .bang, talking: true)
let sameEnd = (0..<120).allSatisfy { step in
    let tap: Float = step == 0 ? 1 : 0, voice: Float = step == 24 ? 1 : 0
    return rumble.step(tap: max(tap, voice), surprise: tap * 5 + voice * 0.5, buzz: 0, depth: step < 24 ? 0.8 : 0, scene: overTalk)
        == steady.step(tap: tap, surprise: tap * 5, buzz: 0, depth: 0.8, scene: overTalk)
}
expect("a voice doesn't cut a rumble short", sameEnd)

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
expect("one odd result doesn't mean talking", !track([[("speech", 0.9)]]).talking)
expect("speech is talking, singing isn't", track([[("speech", 0.9)], [("speech", 0.9)]]).talking
       && !track(Array(repeating: [("speech", 0.6), ("singing", 0.8)], count: 5)).talking)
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

let labels = Scores.bangs.union(Scores.thunders).union(Scores.glasses).union(Scores.voices).union(Scores.musics)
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
