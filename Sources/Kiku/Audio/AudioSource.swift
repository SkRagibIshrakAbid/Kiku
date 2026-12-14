import AVFoundation

/// Anything that produces audio buffers in its own native format.
/// The handler is called on a real-time or audio thread and must not block.
protocol AudioCapture: AnyObject {
    func start(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws
    func stop()
}

/// Which input the user wants to translate. Only one runs at a time.
enum InputSource: Hashable, Codable {
    /// All system audio (nil) or the audio of one app, by bundle id.
    case system(appBundleID: String?)
    /// A microphone, by Core Audio device UID (nil = system default input).
    case mic(deviceUID: String?)

    var isMic: Bool { if case .mic = self { return true } else { return false } }
}

extension AVAudioFormat {
    /// The format the whole pipeline works in: 16 kHz mono Float32.
    static let speech16k = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                         channels: 1, interleaved: false)!
}

/// Converts PCM buffers of any format to one fixed target format.
/// Not thread-safe: call it from one thread only.
final class PCMConverter {
    let target: AVAudioFormat
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init(target: AVAudioFormat) { self.target = target }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        if sourceFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.downmix = true
            sourceFormat = buffer.format
        }
        guard let converter else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }
        if status == .error || out.frameLength == 0 { return nil }
        return out
    }
}

extension AVAudioPCMBuffer {
    /// Samples of channel 0 as an array (Float32 buffers only).
    var monoSamples: [Float] {
        guard let data = floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(frameLength)))
    }

    /// Root-mean-square level, 0…1 (Float32 buffers only).
    var rmsLevel: Float {
        guard let data = floatChannelData, frameLength > 0 else { return 0 }
        let n = Int(frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += data[0][i] * data[0][i] }
        return (sum / Float(n)).squareRoot()
    }
}
