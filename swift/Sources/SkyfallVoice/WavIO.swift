import AVFoundation
import Foundation
import SkyfallCore

// ---------------------------------------------------------------------------
// WAV I/O for the bench
//
// The fixtures are `say`-rendered speech (scripts/make_voice_wavs.sh,
// make_filler_wavs.sh, make_natural_wavs.sh). The generator scripts write
// 24 kHz mono int16 (the natural set) or 16 kHz mono int16 (the voice and
// filler sets); the read path also accepts 44.1 kHz recordings, stereo
// files, and 32-bit float or 24/32-bit int PCM, because the session's mic
// path only ever sees 16 kHz mono float: `WavFile.readMono16k` converts any
// of those to the pipeline's shape before the ChunkPacer feeds them.
// ---------------------------------------------------------------------------

public struct WavFile {
    public var sampleRate: Double
    public var samples: [Float]

    public init(sampleRate: Double, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    /// 16-bit mono int16 PCM at the file's own rate.
    public func write(to url: URL) throws {
        try data().write(to: url)
    }

    /// The same 16-bit mono PCM WAV as `write`, in memory (Cloud STT uploads it).
    public func data() -> Data {
        var data = Data()
        func u32(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func u16(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        let rate = Int32(sampleRate.rounded())
        data.append(contentsOf: Array("RIFF".utf8))
        u32(UInt32(36 + samples.count * 2))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        u32(16)
        u16(1) // PCM
        u16(1) // mono
        u32(UInt32(rate))
        u32(UInt32(rate * 2))
        u16(2)
        u16(16)
        data.append(contentsOf: Array("data".utf8))
        u32(UInt32(samples.count * 2))
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            u16(UInt16(bitPattern: Int16(clamped * 32767)))
        }
        return data
    }

    /// Read a WAV: any of the RIFF PCM/WAVE_FORMAT formats the bench or a
    /// recorder produces (16/24/32-bit int, 32-bit float), any channel count
    /// (downmixed to mono), any sample rate. Samples come back normalised to
    /// [-1, 1] at the file's own rate; `readMono16k` converts to the
    /// pipeline's 16 kHz mono.
    public static func read(_ url: URL) throws -> WavFile {
        let data = try Data(contentsOf: url)
        let count = data.count
        guard count > 12 else { throw SkyfallError("\(url.path) is not a WAV file") }
        // Little-endian readers over any Int-indexed byte buffer: the header
        // lives in `data`, the samples in the `pcm` slice.
        func u16<S: Collection>(_ buffer: S, at offset: Int) -> UInt16
            where S.Element == UInt8, S.Index == Int {
            UInt16(buffer[offset]) | UInt16(buffer[offset + 1]) << 8
        }
        func u32<S: Collection>(_ buffer: S, at offset: Int) -> UInt32
            where S.Element == UInt8, S.Index == Int {
            UInt32(buffer[offset]) | UInt32(buffer[offset + 1]) << 8
                | UInt32(buffer[offset + 2]) << 16 | UInt32(buffer[offset + 3]) << 24
        }
        func fourcc(at offset: Int) -> String {
            String(bytes: data[offset..<offset + 4], encoding: .ascii) ?? ""
        }
        guard fourcc(at: 0) == "RIFF", fourcc(at: 8) == "WAVE" else {
            throw SkyfallError("\(url.path) is not a WAV file")
        }

        var formatTag: Int = 1
        var channels = 1
        var sampleRate: Int = 16000
        var bits = 16
        var pcm: [UInt8] = []

        var position = 12
        while position + 8 <= count {
            let id = fourcc(at: position)
            let size = Int(u32(data, at: position + 4))
            let body = position + 8
            guard body + size <= count else { break }
            switch id {
            case "fmt ":
                guard size >= 16 else { break }
                formatTag = Int(u16(data, at: body))
                channels = Int(u16(data, at: body + 2))
                sampleRate = Int(u32(data, at: body + 4))
                bits = Int(u16(data, at: body + 14))
            case "data":
                pcm = Array(data[body..<body + size])
            default:
                break
            }
            position = body + size + (size % 2)
        }

        guard channels >= 1, sampleRate > 0, !pcm.isEmpty else {
            throw SkyfallError("\(url.path) has no audio data")
        }
        // formatTag 1 = PCM int, 3 = IEEE float. Bytes per frame across
        // channels; each frame downmixes to one mono sample.
        let bytesPerSample = max(1, bits / 8)
        let frameBytes = bytesPerSample * channels
        guard frameBytes > 0, pcm.count >= frameBytes else {
            throw SkyfallError("\(url.path) has no complete frame")
        }
        let frames = pcm.count / frameBytes
        var samples = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<channels {
                let offset = frame * frameBytes + channel * bytesPerSample
                var value: Float = 0
                switch (formatTag, bits) {
                case (1, 16):
                    value = Float(Int16(bitPattern: u16(pcm, at: offset))) / 32768.0
                case (1, 24):
                    let raw = (Int32(pcm[offset])) | (Int32(pcm[offset + 1]) << 8)
                        | (Int32(pcm[offset + 2]) << 16)
                    value = Float((raw << 8) >> 8) / 8388608.0
                case (1, 32):
                    value = Float(Int32(bitPattern: u32(pcm, at: offset))) / 2147483648.0
                case (3, 32):
                    let raw = u32(pcm, at: offset)
                    value = Float(bitPattern: raw)
                default:
                    throw SkyfallError(
                        "\(url.path): unsupported WAV format (tag \(formatTag), \(bits) bits)"
                    )
                }
                sum += value
            }
            samples[frame] = sum / Float(channels)
        }
        return WavFile(sampleRate: Double(sampleRate), samples: samples)
    }

    /// Read a WAV and convert it to the session pipeline's shape: 16 kHz
    /// mono. Files already 16 kHz mono pass through with a resample no-op.
    public static func readMono16k(_ url: URL) throws -> WavFile {
        try toMono16k(read(url))
    }
}

public struct SkyfallVoiceError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

// ---------------------------------------------------------------------------
// Silence padding and speech boundary detection
// ---------------------------------------------------------------------------

/// Pad `samples` with `before` seconds of silence at the front and `after`
/// seconds at the back.
public func padSilence(_ samples: [Float], sampleRate: Double, before: Double, after: Double) -> [Float] {
    let lead = Int((before * sampleRate).rounded())
    let tail = Int((after * sampleRate).rounded())
    return [Float](repeating: 0, count: lead) + samples + [Float](repeating: 0, count: tail)
}

/// First and last sample whose absolute amplitude exceeds `threshold`, with a
/// small hop window so a single spike does not count. Returns nil when the
/// whole file is below threshold.
public func speechBounds(
    _ samples: [Float], threshold: Float = 0.02, window: Int = 16
) -> (start: Int, end: Int)? {
    var first: Int?
    var last: Int?
    var index = 0
    while index < samples.count {
        let upper = min(index + window, samples.count)
        var peak: Float = 0
        var position = index
        while position < upper {
            peak = max(peak, abs(samples[position]))
            position += 1
        }
        if peak >= threshold {
            if first == nil { first = index }
            last = upper - 1
        }
        index = upper
    }
    guard let first, let last else { return nil }
    return (first, last)
}

/// Resample any WAV to 16 kHz mono with AVAudioConverter - the converter
/// `afconvert` uses - so the bench hears what afconvert renders (round 11b:
/// the old windowed averaging boxcarred the onset, and 24 kHz `say` renders
/// lost their first words - "Search for X on Y" was heard as "X on Y"). The
/// converter low-passes properly, keeps the first samples, and downmixes
/// stereo in the same pass.
public func toMono16k(_ wav: WavFile) throws -> WavFile {
    guard wav.sampleRate != 16000 else { return wav }
    let sourceFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: wav.sampleRate, channels: 1,
        interleaved: false
    )!
    let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!
    guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
        throw SkyfallError("toMono16k: no converter from \(wav.sampleRate) Hz to 16000 Hz")
    }
    guard let source = AVAudioPCMBuffer(
        pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(wav.samples.count)
    ) else {
        throw SkyfallError("toMono16k: source buffer for \(wav.samples.count) frames")
    }
    source.frameLength = AVAudioFrameCount(wav.samples.count)
    wav.samples.withUnsafeBufferPointer { pointer in
        source.floatChannelData![0].update(from: pointer.baseAddress!, count: wav.samples.count)
    }

    // The whole input is supplied once; the converter reads what it needs
    // from that buffer and drains the filter. The output room carries the
    // resampled length plus slack for the filter's latency.
    let capacity = AVAudioFrameCount(
        Double(wav.samples.count) * 16000 / wav.sampleRate
    ) + 4096
    guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
        throw SkyfallError("toMono16k: output buffer for \(capacity) frames")
    }
    var supplied = false
    var error: NSError?
    let status: AVAudioConverterOutputStatus = converter.convert(
        to: output, error: &error
    ) { _, outStatus in
        if !supplied {
            supplied = true
            outStatus.pointee = .haveData
            return source
        }
        outStatus.pointee = .endOfStream
        return nil
    }
    if let error {
        throw SkyfallError("toMono16k: \(error.localizedDescription)")
    }
    guard status != .error else {
        throw SkyfallError("toMono16k: conversion failed for \(wav.samples.count) frames")
    }
    let samples = UnsafeBufferPointer(
        start: output.floatChannelData![0], count: Int(output.frameLength)
    )
    return WavFile(sampleRate: 16000, samples: Array(samples))
}