// Runs bzzt's own code on a made-up beat, as if music had been playing for a while, and prints what `bzzt listen` would
// send to the motor, as JSON for graphs.py. Moves no motor. Give it audio files to print only each one's strongest level
// instead.
//
//   swiftc -O detector.swift feel.swift recogniser.swift docs/simulate.swift -parse-as-library -o build/simulate && ./build/simulate > docs/beat.json

import AVFoundation

func nowMS() -> Double { 0 }  // the recogniser wants it, but doesn't run here

// Copied from `Style.quiet`, `listen` and `Motor.softPulse`.
let styleStrength = 0.44, chunkMS = 1000.0 / 120

struct Pulse { var ms: Double; var strength: Double; var steps: Int }

func pulses(_ samples: [Float], rate: Double) -> [Pulse] {
    var detector = Detector(rate: rate), out: [Pulse] = []
    var swell = Swell(chunk: chunkMS), tap: Float = 0, kick: Float = 0, leftover = 0.0, next = chunkMS
    let limit = min(1, cbrt(30.0 / 208) / (styleStrength * 1.5))
    samples.withUnsafeBufferPointer { all in
        for start in stride(from: 0, to: all.count - 127, by: 128) {
            if let news = detector.process(all.baseAddress! + start, count: 128) { tap = max(tap, news.strength) }
            kick = max(kick, detector.kick)
            let now = Double(start + 128) / rate * 1000
            guard now >= next else { continue }
            next += chunkMS
            let level = swell.step(tap: tap, buzz: detector.buzz, kick: kick, depth: detector.depth,
                                   scene: Scene(isMusic: true), limit: limit)
            (tap, kick) = (0, 0)
            let strength = min(0.75, level * styleStrength * 1.5)
            let wanted = min(30, 208 * pow(strength, 3))
            guard strength >= 0.01, wanted >= 0.5 else { leftover = 0; out.append(Pulse(ms: now, strength: strength, steps: 0)); continue }
            let steps = min(30, max(1, (wanted + leftover).rounded()))
            leftover = min(1, max(-1, wanted + leftover - steps))
            out.append(Pulse(ms: now, strength: strength, steps: Int(steps)))
        }
    }
    return out
}

/// Four seconds at 120 beats a minute: kick, off-beat hi-hat, a bass line and a quiet chord.
func beat(rate: Double) -> [Float] {
    var random = SystemRandomNumberGenerator()
    let kicks = [0, 1, 2, 3.5, 4, 5, 6, 6.75].map { $0 * 0.5 }
    let bass: [(start: Double, length: Double, hz: Double)] = [(1.0, 0.45, 55), (2.5, 0.8, 49), (3.5, 0.3, 65)]
    return (0..<Int(4 * rate)).map { i in
        let t = Double(i) / rate
        var x = 0.0
        for k in kicks where t >= k {
            let s = t - k
            x += 0.6 * sin(2 * .pi * (55 * s + 3 * (1 - exp(-s / 0.02)))) * exp(-s / 0.08)
        }
        for note in bass where t >= note.start && t < note.start + note.length {
            let s = t - note.start
            x += 0.3 * sin(2 * .pi * note.hz * s) * min(1, s / 0.02) * min(1, (note.length - s) / 0.08)
        }
        let hat = (t + 0.25).truncatingRemainder(dividingBy: 0.5)
        x += 0.1 * Double.random(in: -1...1, using: &random) * exp(-hat / 0.02)
        for hz in [220.0, 277, 330] { x += 0.015 * sin(2 * .pi * hz * t) }
        return Float(x)
    }
}

@main struct Simulate {
    static func main() throws {
        let files = CommandLine.arguments.dropFirst()
        for path in files {
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            let strongest = pulses(samples, rate: file.processingFormat.sampleRate).map(\.strength).max() ?? 0
            print(String(format: "%.2f", strongest))
        }
        if !files.isEmpty { return }
        let rate = 48000.0, samples = beat(rate: rate), bin = 48  // 1 ms
        let sound = stride(from: 0, to: samples.count, by: bin).map { samples[$0..<$0 + bin].map(abs).max()! }
        let motor = pulses(samples, rate: rate)
        print("{\"soundBinMS\": 1, \"sound\": [\(sound.map { String(format: "%.3f", $0) }.joined(separator: ", "))],")
        print(" \"pulses\": [\(motor.map { String(format: "[%.1f, %d]", $0.ms, $0.steps) }.joined(separator: ", "))]}")
    }
}
