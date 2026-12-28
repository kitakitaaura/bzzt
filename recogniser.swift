// Tells gunshots, explosions, thunder, breaking glass, talking and music apart with the sound recogniser built into
// macOS. Everything stays on this Mac.

import AVFoundation
import SoundAnalysis

/// What is going on in the sound, as far as the recogniser can tell.
struct Scene: Equatable {
    enum Action { case bang, thunder, glass }

    var action: Action?
    /// The recogniser was sure of the bang, enough to feel the next ones over people talking.
    var isClear = false
    var talking = false

    var name: String {
        let sounds = [action.map { "\($0)" }, talking ? "talking" : nil].compactMap { $0 }
        return sounds.isEmpty ? "nothing special" : sounds.joined(separator: " over ")
    }
}

/// How sure the recogniser is of each kind of sound, 0 to 1.
struct Scores {
    var bang = 0.0, thunder = 0.0, glass = 0.0, talking = 0.0, music = 0.0

    /// Gunshots and explosions share a kind, because the recogniser mixes them up.
    static let bangs: Set<String> = ["gunshot_gunfire", "firecracker", "boom", "artillery_fire", "eruption", "fireworks"]
    static let thunders: Set<String> = ["thunder", "thunderstorm"]
    static let glasses: Set<String> = ["glass_breaking"]
    static let voices: Set<String> = ["speech", "shout", "yell", "whispering", "babble", "chatter", "screaming"]
    /// Singing and rapping count as music, so songs with vocals keep their beat.
    static let musics: Set<String> = [
        "music", "singing", "rapping", "choir_singing", "drum", "drum_kit", "bass_drum", "snare_drum", "bass_guitar",
        "electric_guitar", "acoustic_guitar", "guitar", "piano", "electric_piano", "keyboard_musical", "synthesizer",
        "orchestra", "percussion", "hi_hat", "cymbal", "organ", "disc_scratching",
    ]

    init() {}

    init(_ labels: some Sequence<(String, Double)>) {
        for (label, confidence) in labels {
            if Self.bangs.contains(label) { bang = max(bang, confidence) }
            if Self.thunders.contains(label) { thunder = max(thunder, confidence) }
            if Self.glasses.contains(label) { glass = max(glass, confidence) }
            if Self.voices.contains(label) { talking = max(talking, confidence) }
            if Self.musics.contains(label) { music = max(music, confidence) }
        }
    }
}

/// Turns a stream of scores into a steady scene.
struct SceneTracker {
    // Edit these to retune.
    /// How sure the recogniser must be.
    static let enough = 0.3
    /// The same while music plays, or for a bang to be felt over talking. Drums can pass for gunshots.
    static let clear = 0.5
    /// How sure it must be that music plays. Silence alone scores 0.34.
    static let musical = 0.5
    /// How sure it must be that someone is talking.
    static let talk = 0.5

    /// An answer comes about half a second after its sound, too late for a lone shot. So a bang or breaking glass
    /// is remembered for this many results (3 seconds) to shape the ones that follow. Music ends it at once.
    static let memory = 15

    private(set) var scene = Scene()
    private var talkCount = 0
    private var remembered = 0

    mutating func update(_ scores: Scores) {
        let needed = scores.music >= Self.musical ? Self.clear : Self.enough
        let best = max(scores.bang, scores.thunder, scores.glass)
        if best < needed {
            remembered -= 1
            if remembered <= 0 || scores.music >= Self.musical { scene.action = nil }
        } else if best == scores.bang {
            scene.action = .bang
        } else {
            scene.action = best == scores.thunder ? .thunder : .glass
        }
        if best >= needed { remembered = scene.action == .thunder ? 0 : Self.memory }
        scene.isClear = scene.action == .bang && (scene.isClear || scores.bang >= Self.clear)

        // Two results in a row must agree before talking starts or stops, so one odd result changes nothing.
        let talking = scores.talking >= Self.talk && scores.talking > scores.music
        talkCount = talking == scene.talking ? 0 : talkCount + 1
        if talkCount >= 2 {
            scene.talking = talking
            talkCount = 0
        }
    }
}

/// Listens in the background. The audio callback hands it samples with `add`, and `scene` holds the latest answer.
final class Recogniser: NSObject, SNResultsObserving, @unchecked Sendable {
    /// Each result covers this much sound, and a new one comes every fifth of it.
    static let window = 1.0
    static let overlap = 0.8
    /// An answer this old no longer counts, in ms.
    static let expiry = 3000.0
    /// How much silence to listen to before stopping, in seconds. It has to be long enough to notice that people
    /// stopped talking.
    static let patience = 2.0

    private let rate: Double
    private let format: AVAudioFormat
    private let queue = DispatchQueue(label: "bzzt.recogniser", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var analyzer: SNAudioStreamAnalyzer?
    private var position: AVAudioFramePosition = 0
    private var tracker = SceneTracker()
    private let onChange: @Sendable (Scene) -> Void

    // The audio callback writes here and must never wait or allocate, so the space is set aside beforehand.
    private let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
    private let ring: UnsafeMutablePointer<Float>
    private let size: Int
    private var written = 0, read = 0
    private var silentFor: Int
    private let quietLimit: Int

    private var latest = Scene()
    private var latestTime = -1e9

    init(rate: Double, onChange: @escaping @Sendable (Scene) -> Void) {
        self.rate = rate
        self.onChange = onChange
        size = Int(rate)
        quietLimit = Int(rate * Self.patience)
        silentFor = quietLimit
        ring = .allocate(capacity: size)
        ring.initialize(repeating: 0, count: size)
        lock.initialize(to: os_unfair_lock())
        format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        super.init()
    }

    deinit {
        ring.deallocate()
        lock.deallocate()
    }

    func start() {
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(50), leeway: .milliseconds(10))
            timer.setEventHandler { [weak self] in self?.drain() }
            timer.resume()
            self.timer = timer
        }
    }

    /// Loading takes a while, so it waits for the first sound. If it fails, everything still works and feels the usual
    /// way.
    private func load() {
        analyzer = SNAudioStreamAnalyzer(format: format)
        guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return }
        request.windowDuration = CMTime(seconds: Self.window, preferredTimescale: 48000)
        request.overlapFactor = Self.overlap
        try? analyzer?.add(request, withObserver: self)
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            analyzer?.removeAllRequests()
            analyzer = nil
        }
    }

    /// Called from the audio callback. After a while of silence, or of sound too faint to feel, it stops, so an idle Mac
    /// does no work.
    func add(_ samples: UnsafePointer<Float>, count: Int, isSilent: Bool) {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        silentFor = isSilent ? silentFor + count : 0
        if silentFor > quietLimit { return }
        for i in 0..<count { ring[(written + i) % size] = samples[i].isFinite ? samples[i] : 0 }
        written += count
    }

    private func drain() {
        os_unfair_lock_lock(lock)
        if written - read > size { read = written - size }  // fell a whole second behind
        let count = written - read
        os_unfair_lock_unlock(lock)
        guard count > 0 else { return }
        if analyzer == nil { load() }
        guard let analyzer, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { return }
        buffer.frameLength = AVAudioFrameCount(count)
        let out = buffer.floatChannelData![0]
        os_unfair_lock_lock(lock)
        for i in 0..<count { out[i] = ring[(read + i) % size] }
        read += count
        os_unfair_lock_unlock(lock)
        analyzer.analyze(buffer, atAudioFramePosition: position)
        position += AVAudioFramePosition(count)
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let old = tracker.scene
        // What was going on before a long silence says nothing about now.
        if nowMS() - latestTime > Self.expiry { tracker = SceneTracker() }
        tracker.update(Scores(result.classifications.lazy.map { ($0.identifier, $0.confidence) }))
        os_unfair_lock_lock(lock)
        latest = tracker.scene
        latestTime = nowMS()
        os_unfair_lock_unlock(lock)
        if tracker.scene != old { onChange(tracker.scene) }
    }

    var scene: Scene {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return nowMS() - latestTime < Self.expiry ? latest : Scene()
    }
}
