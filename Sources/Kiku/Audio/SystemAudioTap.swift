import AVFoundation
import CoreAudio

/// Captures what the Mac is playing, using a Core Audio process tap (macOS 14.2+).
/// Either all system audio (except this app) or the audio of a single app.
final class SystemAudioTap: AudioCapture {
    private let appBundleID: String?
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "Kiku.SystemAudioTap", qos: .userInteractive)

    init(appBundleID: String?) { self.appBundleID = appBundleID }

    deinit { stop() }

    func start(_ handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        stop()

        let description: CATapDescription
        if let appBundleID {
            let processes = AudioApp.processObjects(forApp: appBundleID)
            guard !processes.isEmpty else {
                throw NSError(domain: "Kiku", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "That app isn't playing audio right now. Start playback and try again."])
            }
            description = CATapDescription(stereoMixdownOfProcesses: processes)
        } else {
            let exclude = AudioApp.ownProcessObject.map { [$0] } ?? []
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: exclude)
        }
        description.uuid = UUID()
        description.name = "Kiku tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        try check(AudioHardwareCreateProcessTap(description, &tapID), "Creating the audio tap")

        // The tap's stream format.
        var asbd = CA.get(tapID, kAudioTapPropertyFormat, default: AudioStreamBasicDescription())
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            stop()
            throw NSError(domain: "Kiku", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown tap audio format"])
        }

        // A private aggregate device that contains the tap, clocked by the default output device.
        guard let outputUID = CA.deviceUID(CA.defaultOutputDevice) else {
            stop()
            throw NSError(domain: "Kiku", code: 3, userInfo: [NSLocalizedDescriptionKey: "No audio output device"])
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Kiku Tap",
            kAudioAggregateDeviceUIDKey: "Kiku-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        do {
            try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID),
                      "Creating the aggregate device")
            try check(AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateID, queue) { _, inputData, _, _, _ in
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData,
                                                    deallocator: nil) else { return }
                handler(buffer)
            }, "Creating the audio callback")
            try check(AudioDeviceStart(aggregateID, ioProcID), "Starting the audio tap")
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        if aggregateID != kAudioObjectUnknown {
            if let ioProcID {
                AudioDeviceStop(aggregateID, ioProcID)
                AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
        }
        ioProcID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}
