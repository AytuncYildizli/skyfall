import AVFoundation
import Testing
@testable import SkyfallSession

@Suite struct MicResamplerTests {
    /// One second of a tone on one channel, fed 100 ms at a time.
    private func level(rate: Double, channels: UInt32, on active: Int) throws -> (rms: Double, count: Int) {
        let layout = try #require(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels))
        let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: rate, interleaved: false, channelLayout: layout
        )
        let resampler = MicResampler()
        let chunk = Int(rate / 10)
        var out = [Float]()
        for part in 0..<10 {
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)))
            buffer.frameLength = AVAudioFrameCount(chunk)
            for channel in 0..<Int(channels) {
                for frame in 0..<chunk {
                    let time = Double(part * chunk + frame) / rate
                    buffer.floatChannelData![channel][frame] = channel == active ? Float(0.5 * sin(2 * .pi * 440 * time)) : 0
                }
            }
            out += try #require(resampler.convert(buffer)).samples
        }
        let middle = out[4000..<12000]
        return ((middle.reduce(0.0) { $0 + Double($1 * $1) } / 8000).squareRoot(), out.count)
    }

    @Test("A microphone on any channel of any device is heard at full level", arguments: [
        (1, 0), (2, 0), (2, 1), (4, 0), (4, 2), (9, 0), (9, 8),
    ])
    func channels(channels: Int, active: Int) throws {
        for rate in [16000.0, 24000, 44100, 48000] {
            let result = try level(rate: rate, channels: UInt32(channels), on: active)
            #expect(abs(result.rms - 0.3535) < 0.01, "\(rate) Hz: \(result.rms)")
            #expect(abs(result.count - 16000) < 250, "\(rate) Hz: \(result.count)")
        }
    }
}
