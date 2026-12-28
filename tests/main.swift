// Runs the detector on made-up sounds, and on any audio files given as arguments. Moves no motor.

import AVFoundation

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
