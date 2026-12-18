import AVFoundation
import CoreAudio
import SawtCore
import SawtAudio

/// Records the microphone and delivers mono PCM16 at 24 kHz in ~100 ms chunks (R2.3, R5.1).
final class AudioRecorder {
    /// Called on an internal queue with each converted chunk.
    var onChunk: ((Data) -> Void)?

    private var engine: AVAudioEngine?
    var isRunning: Bool { engine != nil }

    /// Starts recording from the given device (nil = system default input).
    func start(deviceID: AudioDeviceID?) throws {
        guard !isRunning else { return }
        // A stopped engine can retain the previous device’s sample rate.
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let deviceID, let unit = input.audioUnit {
            var id = deviceID
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            if status != noErr { Log.info("could not select microphone \(deviceID) (status \(status)); using default") }
        }
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate.isFinite,
              hardware.sampleRate >= 10, hardware.sampleRate <= Double(UInt32.max) else {
            throw NSError(domain: "AudioRecorder", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "No usable microphone input."])
        }
        let converter = MicrophoneConverter()
        try SawtAudio.start(engine, input: input, bufferSize: AVAudioFrameCount(hardware.sampleRate / 10)) {
            [onChunk] buffer, _ in
            if let data = converter.convert(buffer) { onChunk?(data) }
        }
        self.engine = engine
    }

    func stop() {
        guard let engine else { return }
        self.engine = nil
        SawtAudio.stop(engine, input: engine.inputNode)
    }

    // MARK: - Devices

    struct Device: Hashable { let id: AudioDeviceID; let uid: String; let name: String }

    /// Audio devices that have input channels.
    static func inputDevices() -> [Device] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            guard inputChannelCount(id) > 0 else { return nil }
            let name = stringProperty(id, kAudioObjectPropertyName) ?? "Device \(id)"
            // AVAudioEngine creates a private aggregate device; it isn't a microphone.
            guard !name.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            return Device(id: id, uid: stringProperty(id, kAudioDevicePropertyDeviceUID) ?? "\(id)", name: name)
        }
    }

    static func device(withUID uid: String) -> Device? {
        inputDevices().first { $0.uid == uid }
    }

    private static func inputChannelCount(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioDevicePropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let v = value else { return nil }
        return v.takeRetainedValue() as String
    }
}

/// Owned by one tap. Rebuild the converter when the delivered format changes.
final class MicrophoneConverter {
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                          sampleRate: Double(AudioFormat.sampleRate),
                                          channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.frameLength > 0 else { return nil }
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: outFormat)
        }
        guard let converter else { return nil }
        let ratio = outFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let error { Log.info("audio conversion failed: \(error.localizedDescription)"); return nil }
        guard out.frameLength > 0, let samples = out.int16ChannelData else { return nil }
        return Data(bytes: samples[0], count: Int(out.frameLength) * AudioFormat.bytesPerSample)
    }
}
