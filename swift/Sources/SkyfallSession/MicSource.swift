import AVFoundation
import Foundation
import SkyfallVoice

// ---------------------------------------------------------------------------
// MicSource — AVAudioEngine input tap, per-chunk RMS + 16 kHz resample
//
// The tap runs on the audio thread; everything delivered through `onChunk`
// (level for the waveform, samples for the VAD) is a plain copy.
// ---------------------------------------------------------------------------

public enum MicError: Error {
    case noInputFormat
}

final class MicSource {
    let engine = AVAudioEngine()
    /// 16 kHz mono float samples, plus the chunk's RMS level.
    var onChunk: (([Float], Double) -> Void)?
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!

    func start() throws {
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInputFormat }
        if abs(format.sampleRate - 16000) > 1 {
            converter = AVAudioConverter(from: format, to: targetFormat)
        }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2400, format: nil) { buffer, _ in
            guard let channel = buffer.floatChannelData else { return }
            let count = Int(buffer.frameLength)
            guard count > 0 else { return }
            var samples = [Float](repeating: 0, count: count)
            for index in 0..<count { samples[index] = channel[0][index] }
            var sum = 0.0
            for sample in samples { sum += Double(sample) * Double(sample) }
            let rms = sqrt(sum / Double(count))
            let output = self.converter.map { Self.resample($0, samples) } ?? samples
            self.onChunk?(output, rms)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }

    /// One input buffer through the converter (the tap's buffers are small,
    /// so a single convert call per chunk is enough).
    private static func resample(_ converter: AVAudioConverter, _ samples: [Float]) -> [Float] {
        let inputFormat = converter.inputFormat
        let outputFormat = converter.outputFormat
        var out = [Float]()
        samples.withUnsafeBufferPointer { input in
            guard let base = input.baseAddress, !input.isEmpty else { return }
            let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(input.count))!
            inputBuffer.frameLength = AVAudioFrameCount(input.count)
            inputBuffer.floatChannelData![0].update(from: base, count: input.count)
            let ratio = 16000 / inputFormat.sampleRate
            let outputBuffer = AVAudioPCMBuffer(
                pcmFormat: outputFormat,
                frameCapacity: AVAudioFrameCount(Double(input.count) * ratio) + 16
            )!
            var suppliedInput = false
            converter.convert(to: outputBuffer, error: nil) { _, status in
                guard !suppliedInput else {
                    status.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                status.pointee = .haveData
                return inputBuffer
            }
            if let channel = outputBuffer.floatChannelData {
                out.append(contentsOf: UnsafeBufferPointer(start: channel[0], count: Int(outputBuffer.frameLength)))
            }
        }
        return out
    }
}
