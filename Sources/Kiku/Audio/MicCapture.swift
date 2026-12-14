import AVFoundation
import AudioToolbox
import CoreAudio

/// Captures a microphone with AVAudioEngine.
final class MicCapture: AudioCapture {
    private let engine = AVAudioEngine()
    private let deviceUID: String?

    init(deviceUID: String?) { self.deviceUID = deviceUID }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func start(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        let input = engine.inputNode

        if let deviceUID, let device = CA.device(forUID: deviceUID), let unit = input.audioUnit {
            var id = device
            try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                           &id, UInt32(MemoryLayout<AudioObjectID>.size)),
                      "Selecting the microphone")
        }

        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Kiku", code: 10,
                          userInfo: [NSLocalizedDescriptionKey: "The microphone isn't available."])
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in handler(buffer) }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
