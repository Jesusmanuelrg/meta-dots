import CoreAudio
import Foundation

enum MicRoute {
    static let virtualMicName = ProcessInfo.processInfo.environment["VOICE_DEVICE"] ?? "BlackHole 2ch"
    private static let previousFile = URL(fileURLWithPath: userTemporaryDirectory ?? NSTemporaryDirectory()).appendingPathComponent("mac-helper-previous-input")
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func string(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = address(selector)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func devices() -> [AudioDeviceID] {
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func defaultInput() -> AudioDeviceID? {
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        return AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &id) == noErr ? id : nil
    }

    private static func setDefaultInput(_ device: AudioDeviceID) -> Bool {
        var id = device
        var addr = address(kAudioHardwarePropertyDefaultInputDevice)
        return AudioObjectSetPropertyData(system, &addr, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &id) == noErr
    }

    private static func transport(_ device: AudioDeviceID) -> UInt32 {
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var type = address(kAudioDevicePropertyTransportType)
        return AudioObjectGetPropertyData(device, &type, 0, nil, &size, &transport) == noErr ? transport : 0
    }

    private static func hasInput(_ device: AudioDeviceID) -> Bool {
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var streamBytes: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamBytes) == noErr && streamBytes > 0
    }

    private static func builtInInput() -> AudioDeviceID? {
        devices().first { transport($0) == kAudioDeviceTransportTypeBuiltIn && hasInput($0) }
    }

    /// When the input in use disconnects, macOS falls back to the one chosen before it. After a talk that is the
    /// virtual microphone, so every real microphone is chosen once first, the Mac's own last.
    private static func chooseRealInputs(before previous: AudioDeviceID) {
        let real = [kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeBuiltIn]
        let ranked = devices().compactMap { device -> (device: AudioDeviceID, rank: Int)? in
            guard device != previous, hasInput(device), let rank = real.firstIndex(of: transport(device)) else { return nil }
            return (device, rank)
        }
        for choice in ranked.sorted(by: { $0.rank < $1.rank }) { _ = setDefaultInput(choice.device) }
    }

    static func engage() -> String? {
        guard let target = devices().first(where: { string($0, kAudioObjectPropertyName) == virtualMicName }) else {
            return "no audio device named \(virtualMicName)"
        }
        guard let current = defaultInput() else { return "cannot read the Mac's input device" }
        if current == target, FileManager.default.fileExists(atPath: previousFile.path) { return nil }
        guard let uid = string(current == target ? builtInInput() ?? current : current, kAudioDevicePropertyDeviceUID),
              (try? uid.write(to: previousFile, atomically: true, encoding: .utf8)) != nil else {
            return "cannot remember the current input, so it was left alone"
        }
        return current == target || setDefaultInput(target) ? nil : "could not switch the input to \(virtualMicName)"
    }

    @discardableResult
    static func release() -> String? {
        guard let uid = try? String(contentsOf: previousFile, encoding: .utf8) else { return nil }
        guard let previous = devices().first(where: { string($0, kAudioDevicePropertyDeviceUID) == uid }) ?? builtInInput() else {
            return "the previous input device is gone, so the input stays on \(virtualMicName)"
        }
        chooseRealInputs(before: previous)
        guard setDefaultInput(previous) else { return "could not switch the input back" }
        try? FileManager.default.removeItem(at: previousFile)
        return nil
    }
}
