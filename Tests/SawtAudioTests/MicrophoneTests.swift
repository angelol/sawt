import AVFoundation
import XCTest
import SawtAudio
@testable import Sawt

final class MicrophoneTests: XCTestCase {
    func testRateChangesBetweenBuffers() throws {
        let converter = MicrophoneConverter()
        for rate in [48000, 24000, 48000] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
            let frames = AVAudioFrameCount(rate / 10)
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
            buffer.frameLength = frames
            buffer.floatChannelData![0].initialize(repeating: 0.25, count: Int(frames))
            // The resampler buffers part of its first chunk. Check a full
            // second of mono PCM16, allowing up to one chunk of latency.
            var data = Data()
            for _ in 0..<10 {
                data.append(try XCTUnwrap(converter.convert(buffer)))
            }
            XCTAssertTrue((43200...48000).contains(data.count))
            XCTAssertTrue(data.contains { $0 != 0 })
        }
    }

    func testTapExceptionDoesNotPreventRetry() throws {
        let engine = AVAudioEngine()
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1))
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let node = engine.mainMixerNode
        // A second tap raises an AVFAudio exception just like a route mismatch.
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { _, _ in }
        XCTAssertThrowsError(try SawtAudio.start(engine, input: node, bufferSize: 1024) { _, _ in }) {
            XCTAssertEqual(($0 as NSError).domain, "SawtAudio")
        }
        XCTAssertFalse(engine.isRunning)
        try SawtAudio.start(engine, input: node, bufferSize: 1024) { _, _ in }
        XCTAssertTrue(engine.isRunning)
        SawtAudio.stop(engine, input: node)
        XCTAssertFalse(engine.isRunning)
    }
}
