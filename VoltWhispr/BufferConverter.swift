import AVFoundation

/// Converts captured mic buffers to the format `SpeechAnalyzer` wants
/// (`bestAvailableAudioFormat`). Reuses one `AVAudioConverter` per output
/// format. Passes through untouched when the input already matches.
final class BufferConverter {
    enum ConvertError: Error { case couldNotCreateConverter, couldNotCreateOutputBuffer, conversionFailed(String) }

    private var converter: AVAudioConverter?
    private var lastOutputFormat: AVAudioFormat?

    func convert(_ buffer: AVAudioPCMBuffer, to outputFormat: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let inputFormat = buffer.format
        if inputFormat == outputFormat { return buffer }

        if converter == nil || lastOutputFormat != outputFormat || converter?.inputFormat != inputFormat {
            converter = AVAudioConverter(from: inputFormat, to: outputFormat)
            lastOutputFormat = outputFormat
        }
        guard let converter else { throw ConvertError.couldNotCreateConverter }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1)
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw ConvertError.couldNotCreateOutputBuffer
        }

        var consumed = false
        var nsError: NSError?
        converter.convert(to: output, error: &nsError) { _, statusPtr in
            if consumed { statusPtr.pointee = .noDataNow; return nil }
            consumed = true
            statusPtr.pointee = .haveData
            return buffer
        }
        if let nsError { throw ConvertError.conversionFailed(nsError.localizedDescription) }
        return output
    }
}
