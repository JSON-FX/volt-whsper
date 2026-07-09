import XCTest
import AVFoundation
@testable import VoltWhispr

final class BufferConverterTests: XCTestCase {
    private func buffer(sampleRate: Double, frames: Int) -> AVAudioPCMBuffer {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(frames))!
        buf.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames { buf.floatChannelData![0][i] = sinf(Float(i) * 0.05) }
        return buf
    }

    func testConvertsSampleRateToTarget() throws {
        let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let converter = BufferConverter()
        let out = try converter.convert(buffer(sampleRate: 48000, frames: 4800), to: target)
        XCTAssertEqual(out.format.sampleRate, 16000)
        XCTAssertGreaterThan(out.frameLength, 0)
    }

    // Two converts on the SAME instance with the SAME target format: the second
    // call takes the converter-reuse branch (BufferConverter.swift:16) rather
    // than recreating the AVAudioConverter. Both must still succeed.
    func testReusesConverterAcrossCalls() throws {
        let target = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let converter = BufferConverter()
        let first = try converter.convert(buffer(sampleRate: 48000, frames: 4800), to: target)
        let second = try converter.convert(buffer(sampleRate: 48000, frames: 4800), to: target)
        XCTAssertEqual(first.format.sampleRate, 16000)
        XCTAssertEqual(second.format.sampleRate, 16000)
        XCTAssertGreaterThan(first.frameLength, 0)
        XCTAssertGreaterThan(second.frameLength, 0)
    }

    func testPassthroughWhenFormatsMatch() throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        let input = buffer(sampleRate: 16000, frames: 1600)
        let out = try BufferConverter().convert(input, to: fmt)
        // Passthrough returns the SAME buffer untouched when formats already match.
        XCTAssertTrue(out === input)
        XCTAssertEqual(out.frameLength, input.frameLength)
    }
}
