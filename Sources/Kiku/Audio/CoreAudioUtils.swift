import AppKit
import CoreAudio

struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let what: String
    var errorDescription: String? { "\(what) failed (OSStatus \(status))" }
}

@inline(__always)
func check(_ status: OSStatus, _ what: String) throws {
    if status != noErr { throw CoreAudioError(status: status, what: what) }
}

/// Small helpers around the Core Audio property API.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T {
        var addr = address(selector, scope: scope)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) {
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, $0)
        }
        return status == noErr ? result : value
    }

    static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, of _: T.Type) -> [T] {
        var addr = address(selector, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        let count = Int(size) / MemoryLayout<T>.stride
        let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &addr, 0, nil, &size, pointer) == noErr else { return [] }
        let typed = pointer.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: count))
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> String? {
        var addr = address(selector, scope: scope)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static var defaultOutputDevice: AudioObjectID {
        Self.get(system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(kAudioObjectUnknown))
    }

    static func deviceUID(_ device: AudioObjectID) -> String? { string(device, kAudioDevicePropertyDeviceUID) }

    static func device(forUID uid: String) -> AudioObjectID? {
        array(system, kAudioHardwarePropertyDevices, of: AudioObjectID.self).first { deviceUID($0) == uid }
    }
}

/// A microphone or other input device.
struct InputDevice: Identifiable, Hashable {
    let id: String   // device UID
    let name: String

    static func all() -> [InputDevice] {
        CA.array(CA.system, kAudioHardwarePropertyDevices, of: AudioObjectID.self).compactMap { dev in
            // Keep only devices with input channels.
            let streams = CA.array(dev, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput,
                                   of: AudioObjectID.self)
            guard !streams.isEmpty, let uid = CA.deviceUID(dev) else { return nil }
            // Skip our own private aggregate devices.
            guard !uid.hasPrefix("Kiku") else { return nil }
            let name = CA.string(dev, kAudioObjectPropertyName) ?? uid
            return InputDevice(id: uid, name: name)
        }
    }
}

/// An app that currently has audio processes registered with Core Audio.
struct AudioApp: Identifiable, Hashable {
    let id: String   // bundle id of the app
    let name: String

    /// Apps with Core Audio process objects, grouped by their main bundle id
    /// (so "com.google.Chrome.helper" is grouped under "com.google.Chrome").
    static func all() -> [AudioApp] {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        var result: [String: AudioApp] = [:]
        for proc in CA.array(CA.system, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self) {
            guard let bundle = CA.string(proc, kAudioProcessPropertyBundleID), !bundle.isEmpty,
                  bundle != Bundle.main.bundleIdentifier else { continue }
            guard let app = running.first(where: { app in
                guard let id = app.bundleIdentifier else { return false }
                return bundle == id || bundle.hasPrefix(id + ".")
            }), let appID = app.bundleIdentifier else { continue }
            result[appID] = AudioApp(id: appID, name: app.localizedName ?? appID)
        }
        return result.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Core Audio process objects belonging to the app (main process and helpers).
    static func processObjects(forApp bundleID: String) -> [AudioObjectID] {
        CA.array(CA.system, kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self).filter { proc in
            guard let bundle = CA.string(proc, kAudioProcessPropertyBundleID) else { return false }
            return bundle == bundleID || bundle.hasPrefix(bundleID + ".")
        }
    }

    static var ownProcessObject: AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var addr = CA.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(CA.system, &addr, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }
}
