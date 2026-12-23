import AVFoundation

/// Raises or lowers the microphone's level before speech recognition, by itself or by a fixed amount.
/// It only changes the audio Kiku hears: the Mac's own input volume, which other apps share, stays as it is.
///
/// `settings` can change from any thread; call `process` from one thread only.
final class MicGain: @unchecked Sendable {
    struct Settings: Equatable, Sendable {
        var automatic = true
        var manualDB: Float = 0
    }

    /// What the manual slider offers.
    static let manualRange: ClosedRange<Float> = -12...30

    private static let automaticRange: ClosedRange<Float> = -12...30
    private static let targetLevel: Float = 0.09        // speech RMS that recognition handles well
    private static let deadZoneDB: Float = 2            // close enough: leave the gain alone
    private static let raisePerSecond: Float = 12       // dB; slower up than down, so a shout is tamed quickly
    private static let lowerPerSecond: Float = 30
    private static let loudestNoise: Float = 0.01       // automatic gain never lifts background noise above this
    private static let quietestSpeech: Float = 0.0008   // RMS below this is never taken for speech

    private let lock = NSLock()
    private var _settings: Settings
    var settings: Settings {
        get { lock.withLock { _settings } }
        set { lock.withLock { _settings = newValue } }
    }

    /// The gain applied to the latest buffer.
    private(set) var gainDB: Float
    private var noiseFloor: Float?
    private var speechLevel: Float?

    init(settings: Settings) {
        _settings = settings
        gainDB = settings.automatic ? 0 : settings.manualDB
    }

    /// Applies the gain to a mono Float32 buffer in place.
    /// Returns the level below which the result counts as silence: amplified background noise must not pass for speech.
    @discardableResult
    func process(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return Transcriber.silenceLevel }
        let count = Int(buffer.frameLength)
        let seconds = Float(Double(count) / buffer.format.sampleRate)
        let settings = self.settings
        let rms = buffer.rmsLevel
        trackNoise(rms, seconds: seconds)

        let before = gainDB
        if settings.automatic { adjust(rms, seconds: seconds) } else { gainDB = settings.manualDB }

        // Glide from the old gain to the new one, so a change doesn't click.
        let from = Self.linear(before)
        let step = (Self.linear(gainDB) - from) / Float(count)
        for i in 0..<count { samples[i] = Self.limit(samples[i] * (from + step * Float(i + 1))) }

        let noise = (noiseFloor ?? 0) * Self.linear(gainDB)
        return max(Transcriber.silenceLevel, min(0.03, noise * 2))
    }

    /// Follows the quietest recent level: down quickly, up slowly, so the gaps between words set it.
    private func trackNoise(_ rms: Float, seconds: Float) {
        guard rms > 0.000_01 else { return }   // digital silence (a muted microphone) says nothing about the room
        guard let floor = noiseFloor else { noiseFloor = rms; return }
        noiseFloor = rms < floor ? floor + (rms - floor) * min(1, seconds * 10)
                                 : min(rms, floor * Self.linear(1.5 * seconds))
    }

    /// Moves the gain toward what brings speech to the target level. Pauses leave it alone.
    private func adjust(_ rms: Float, seconds: Float) {
        let noise = noiseFloor ?? rms
        guard rms > max(Self.quietestSpeech, noise * 3) else { return }
        let level = speechLevel ?? rms
        speechLevel = level + (rms - level) * min(1, seconds * (rms > level ? 5 : 1.5))

        var wanted = Self.decibels(Self.targetLevel / speechLevel!)
        wanted = min(wanted, Self.decibels(Self.loudestNoise / max(noise, 0.000_01)))
        wanted = min(max(wanted, Self.automaticRange.lowerBound), Self.automaticRange.upperBound)
        guard abs(wanted - gainDB) > Self.deadZoneDB else { return }
        gainDB = wanted > gainDB ? min(wanted, gainDB + Self.raisePerSecond * seconds)
                                 : max(wanted, gainDB - Self.lowerPerSecond * seconds)
    }

    /// Leaves normal samples alone and rounds off peaks, so nothing goes past ±1.
    private static func limit(_ x: Float) -> Float {
        let knee: Float = 0.8
        let size = abs(x)
        guard size > knee else { return x }
        let rounded = knee + (1 - knee) * tanhf((size - knee) / (1 - knee))
        return x < 0 ? -rounded : rounded
    }

    static func linear(_ db: Float) -> Float { powf(10, db / 20) }
    static func decibels(_ ratio: Float) -> Float { 20 * log10f(ratio) }

    /// "+12 dB"
    static func label(_ db: Float) -> String { String(format: "%+.0f dB", db.rounded() == 0 ? 0 : db) }
}

// MARK: - Built-in checks (`--test-gain`)

extension MicGain {
    static func selfTest() -> Int32 {
        var failures = 0
        func expect(_ ok: Bool, _ what: String) {
            print("\(ok ? "✓" : "✗") \(what)")
            if !ok { failures += 1 }
        }

        /// Half a second of "speech" (noise bursts), half a second of pause, repeated; 40 ms buffers.
        /// Returns the levels of the last two seconds and the highest peak anywhere.
        func run(_ gain: MicGain, speech: Float, noise: Float, seconds: Double) -> (speech: Float, pause: Float, peak: Float, silence: Float) {
            var random = SystemRandomNumberGenerator()
            var speechLevels: [Float] = [], pauseLevels: [Float] = [], peak: Float = 0, silence: Float = 0
            let frames = 640
            for n in 0..<Int(seconds * 25) {
                let talking = n % 25 < 12
                let level = talking ? speech : noise
                let buffer = AVAudioPCMBuffer(pcmFormat: .speech16k, frameCapacity: AVAudioFrameCount(frames))!
                buffer.frameLength = AVAudioFrameCount(frames)
                let data = buffer.floatChannelData![0]
                for i in 0..<frames { data[i] = max(-1, min(1, Float.random(in: -1...1, using: &random) * level * 1.732)) }
                silence = gain.process(buffer)
                for i in 0..<frames { peak = max(peak, abs(data[i])) }
                if Double(n) > (seconds - 2) * 25 {
                    if talking { speechLevels.append(buffer.rmsLevel) } else { pauseLevels.append(buffer.rmsLevel) }
                }
            }
            func mean(_ v: [Float]) -> Float { v.reduce(0, +) / Float(max(1, v.count)) }
            return (mean(speechLevels), mean(pauseLevels), peak, silence)
        }

        let quiet = run(MicGain(settings: .init()), speech: 0.006, noise: 0.0002, seconds: 12)
        expect((0.06...0.13).contains(quiet.speech), "automatic: quiet speech 0.006 → \(quiet.speech)")
        expect(quiet.pause < quiet.silence, "automatic: pauses still count as silence (\(quiet.pause) < \(quiet.silence))")

        let loud = run(MicGain(settings: .init()), speech: 0.4, noise: 0.002, seconds: 6)
        expect((0.06...0.15).contains(loud.speech), "automatic: loud speech 0.4 → \(loud.speech)")

        let good = MicGain(settings: .init())
        _ = run(good, speech: 0.09, noise: 0.001, seconds: 6)
        expect(abs(good.gainDB) <= 2, "automatic: good speech is left alone (\(label(good.gainDB)))")

        let noisy = run(MicGain(settings: .init()), speech: 0.02, noise: 0.004, seconds: 12)
        expect(noisy.pause <= 0.012, "automatic: background noise isn't lifted into speech (\(noisy.pause))")
        expect(noisy.pause < noisy.silence, "automatic: noisy pauses count as silence (\(noisy.pause) < \(noisy.silence))")

        let empty = MicGain(settings: .init())
        _ = run(empty, speech: 0.0003, noise: 0.0003, seconds: 10)
        expect(empty.gainDB == 0, "automatic: an empty room doesn't raise the gain (\(label(empty.gainDB)))")

        let manual = run(MicGain(settings: .init(automatic: false, manualDB: 12)), speech: 0.02, noise: 0.0005, seconds: 4)
        expect((0.075...0.085).contains(manual.speech), "manual +12 dB: 0.02 → \(manual.speech)")

        let hot = run(MicGain(settings: .init(automatic: false, manualDB: 30)), speech: 0.3, noise: 0.001, seconds: 4)
        expect(hot.peak <= 1, "manual +30 dB on loud speech never clips past 1 (\(hot.peak))")

        let live = MicGain(settings: .init(automatic: false, manualDB: 0))
        live.settings.manualDB = 6
        _ = run(live, speech: 0.02, noise: 0.001, seconds: 3)
        expect(live.gainDB == 6, "manual: a change while recording takes effect")

        print(failures == 0 ? "All microphone level checks passed." : "\(failures) failed.")
        return failures == 0 ? 0 : 1
    }
}
