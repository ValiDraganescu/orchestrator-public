import AVFoundation
import CoreAudio
import Foundation
import OrchestratorCore

/// CoreAudio HAL enumeration of audio *input* devices, plus the hook to
/// pin an `AVAudioEngine`'s input to a specific device.
///
/// Why this exists: `AVAudioEngine.inputNode` follows the system default
/// input. With AirPods (Max) connected, macOS routes default input to the
/// AirPods' Bluetooth mic — which for plain HAL clients frequently
/// delivers silence unless the headset actually switches into its
/// hands-free profile. Letting the user pick the MacBook's built-in mic
/// explicitly sidesteps the whole class of "mic hears nothing" routing
/// surprises. Selection is persisted by device UID (stable across
/// reboots/replugs, unlike AudioDeviceID).
enum AudioInputDevices {
    struct InputDevice: Identifiable, Equatable {
        let id: AudioDeviceID
        let uid: String
        let name: String
    }

    /// All devices that have at least one input channel.
    static func list() -> [InputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        ) == noErr else { return [] }
        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs
        ) == noErr else { return [] }

        return deviceIDs.compactMap { id in
            guard inputChannelCount(of: id) > 0,
                  let name = stringProperty(of: id, selector: kAudioObjectPropertyName),
                  let uid = stringProperty(of: id, selector: kAudioDevicePropertyDeviceUID) else {
                return nil
            }
            return InputDevice(id: id, uid: uid, name: name)
        }
    }

    /// Resolve a persisted UID back to a live device (nil if unplugged).
    static func device(forUID uid: String) -> InputDevice? {
        list().first { $0.uid == uid }
    }

    /// The current system-default input device, resolved to a concrete
    /// device. Capture ALWAYS pins a concrete device — leaving the
    /// engine on the implicit default made the input node report a stale
    /// format (48kHz A2DP-side for AirPods whose mic runs 24kHz HFP) and
    /// the tap then never fired. Pinning forces the AU to configure for
    /// the device's real input format.
    static func systemDefault() -> InputDevice? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        ) == noErr, deviceID != 0,
            let name = stringProperty(of: deviceID, selector: kAudioObjectPropertyName),
            let uid = stringProperty(of: deviceID, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }
        return InputDevice(id: deviceID, uid: uid, name: name)
    }

    /// Name of the current system-default input device (for menu display).
    static func systemDefaultName() -> String? {
        systemDefault()?.name
    }

    /// Pin the engine's input AudioUnit to the given device. Must be
    /// called BEFORE `engine.prepare()`/`start()` and before installing
    /// the tap (the input format can change with the device).
    static func pin(_ device: InputDevice, on engine: AVAudioEngine) -> Bool {
        guard let unit = engine.inputNode.audioUnit else { return false }
        var deviceID = device.id
        let status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &deviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            Log.info("AudioInputDevices: pin \(device.name) failed (OSStatus \(status))")
        }
        return status == noErr
    }

    // MARK: - HAL property helpers

    private static func inputChannelCount(of id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &dataSize) == noErr,
              dataSize > 0 else { return 0 }
        let bufferListPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { bufferListPtr.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &dataSize, bufferListPtr) == noErr else {
            return 0
        }
        let bufferList = UnsafeMutableAudioBufferListPointer(
            bufferListPtr.assumingMemoryBound(to: AudioBufferList.self)
        )
        return bufferList.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        of id: AudioDeviceID, selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let value else { return nil }
        return value as String
    }
}
