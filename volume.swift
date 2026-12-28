// How loud the built-in speakers are set, so the vibration can stay hidden under the music.

import CoreAudio

enum Speakers {
    /// The volume of the built-in speakers in dB, minus infinity when muted, or nil when the sound goes elsewhere. Headphones don't hide the
    /// vibration from people nearby, and most screens don't say how loud they are.
    static func volume() -> Double? {
        let output = SystemAudio.defaultOutput()
        guard read(output, kAudioDevicePropertyDataSource, UInt32(0)) == 0x6973_706B,  // 'ispk', internal speakers
              let volume = read(output, kAudioDevicePropertyVolumeDecibels, Float(0)) else { return nil }
        let isMuted = read(output, kAudioDevicePropertyMute, UInt32(0)) == 1
            || read(output, kAudioDevicePropertyVolumeScalar, Float(0)) == 0
        return isMuted ? -.infinity : Double(volume)
    }

    /// What to multiply the strength by right now.
    static func share() -> Double {
        guard Settings.followsVolume, let volume = volume() else { return 1 }
        return Feel.share(volume: volume)
    }

    private static func read<T>(_ device: AudioObjectID, _ property: AudioObjectPropertySelector, _ start: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: property, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = start, size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }
}
