#if os(macOS)
import AudioToolbox
import CoreAudio

/// Welches Mikrofon OSKAR zum Zuhören nimmt.
///
/// Öffnet eine App das Mikrofon von Bluetooth-Kopfhörern (AirPods & Co.), schaltet macOS sie in den Headset-Modus:
/// Die Ausgabe fällt von 48 kHz auf 16–24 kHz, Musik klingt dumpf und leiser – und das bleibt oft auch nach dem Zuhören so.
/// Deshalb hört OSKAR in diesem Fall über das eingebaute Mac-Mikrofon zu; die Kopfhörer bleiben im Musikmodus.
enum MicChoice {
    static let prefKey = "builtInMicWithBluetooth"

    static var enabled: Bool { UserDefaults.standard.object(forKey: prefKey) as? Bool ?? true }

    /// Gerät, auf das der Eingang gestellt werden soll – Standard-Eingang oder, bei Bluetooth, das eingebaute Mikrofon.
    static func preferredInput() -> AudioDeviceID? {
        guard let current = defaultInput() else { return nil }
        guard enabled, isBluetooth(current), let builtIn = builtInMic() else { return current }
        return builtIn
    }

    /// Stellt den Eingang der Engine um. Liefert true, wenn ein anderes als das Standardgerät gewählt wurde.
    @discardableResult
    static func apply(to unit: AudioUnit?) -> Bool {
        guard let unit, var dev = preferredInput() else { return false }
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        return dev != defaultInput()
    }

    private static func defaultInput() -> AudioDeviceID? {
        let id: AudioDeviceID = get(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice, 0)
        return id == 0 ? nil : id
    }

    private static func isBluetooth(_ id: AudioDeviceID) -> Bool {
        let t: UInt32 = get(id, kAudioDevicePropertyTransportType, 0)
        return t == kAudioDeviceTransportTypeBluetooth || t == kAudioDeviceTransportTypeBluetoothLE
    }

    private static func builtInMic() -> AudioDeviceID? {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput,
                                                     mElement: kAudioObjectPropertyElementMain)
            var s: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &s)
            let t: UInt32 = get(id, kAudioDevicePropertyTransportType, 0)
            return s > 0 && t == kAudioDeviceTransportTypeBuiltIn
        }
    }

    private static func get<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ fallback: T) -> T {
        var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value = fallback
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &value) == noErr ? value : fallback
    }
}
#endif
