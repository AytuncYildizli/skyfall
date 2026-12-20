import Foundation

// ---------------------------------------------------------------------------
// WavIO — 16-bit mono WAV read/write for the voice spike
// ---------------------------------------------------------------------------

public struct WavFile {
    public var sampleRate: Double
    public var samples: [Float]

    public init(sampleRate: Double, samples: [Float]) {
        self.sampleRate = sampleRate
        self.samples = samples
    }

    public var durationSeconds: Double { Double(samples.count) / sampleRate }

    /// Write 16-bit little-endian PCM, mono.
    public func write(to url: URL) throws {
        var data = Data(capacity: 44 + samples.count * 2)
        func appendU32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendU16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let dataSize = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        appendU32(36 + dataSize)
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        appendU32(16)
        appendU16(1) // PCM
        appendU16(1) // mono
        appendU32(UInt32(sampleRate))
        appendU32(UInt32(sampleRate * 2)) // byte rate
        appendU16(2) // block align
        appendU16(16) // bits per sample
        data.append(contentsOf: Array("data".utf8))
        appendU32(dataSize)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            appendU16(UInt16(bitPattern: Int16((clamped * 32767).rounded())))
        }
        try data.write(to: url)
    }

    /// Read a 16-bit PCM mono WAV.
    public static func read(_ url: URL) throws -> WavFile {
        let data = try Data(contentsOf: url)
        guard data.count > 44 else { throw SkyfallVoiceError("\(url.path): too small for a WAV") }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { raw in
                UInt32(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian)
            }
        }
        func u16(_ offset: Int) -> UInt16 {
            data.withUnsafeBytes { raw in
                UInt16(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian)
            }
        }
        func tag(_ offset: Int) -> String {
            String(decoding: data.subdata(in: offset..<offset + 4), as: UTF8.self)
        }
        guard tag(0) == "RIFF", tag(8) == "WAVE" else {
            throw SkyfallVoiceError("\(url.path): not a RIFF/WAVE file")
        }
        var offset = 12
        var sampleRate: Double = 16000
        var bitsPerSample: Int = 16
        var channels = 1
        var dataOffset = -1
        var dataSize = 0
        while offset + 8 <= data.count {
            let chunkTag = tag(offset)
            let chunkSize = Int(u32(offset + 4))
            let body = offset + 8
            if chunkTag == "fmt " {
                bitsPerSample = Int(u16(body + 14))
                channels = Int(u16(body + 2))
                sampleRate = Double(u32(body + 4))
            } else if chunkTag == "data" {
                dataOffset = body
                dataSize = min(chunkSize, data.count - body)
                break
            }
            offset = body + chunkSize + (chunkSize % 2)
        }
        guard dataOffset >= 0, bitsPerSample == 16 else {
            throw SkyfallVoiceError("\(url.path): expected 16-bit PCM data chunk")
        }
        var samples = [Float](repeating: 0, count: dataSize / 2 / channels)
        data.withUnsafeBytes { raw in
            let base = raw.bindMemory(to: Int16.self).baseAddress!
            for index in samples.indices {
                samples[index] = Float(base[dataOffset / 2 + index * channels]) / 32767.0
            }
        }
        return WavFile(sampleRate: sampleRate, samples: samples)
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

/// Resample/convert to 16 kHz mono float by simple decimation-aware averaging
/// (say's AIFF output is already 16 kHz when asked, so this is the fallback
/// path for odd inputs).
public func toMono16k(_ wav: WavFile) -> WavFile {
    guard wav.sampleRate != 16000 else { return wav }
    let ratio = wav.sampleRate / 16000
    var out = [Float]()
    out.reserveCapacity(Int(Double(wav.samples.count) / ratio) + 1)
    var position = 0.0
    while Int(position) < wav.samples.count {
        let start = Int(position)
        let end = min(wav.samples.count, Int((position + ratio).rounded()))
        var sum: Float = 0
        var count = 0
        for index in start..<max(start + 1, end) {
            sum += wav.samples[index]
            count += 1
        }
        out.append(sum / Float(count))
        position += ratio
    }
    return WavFile(sampleRate: 16000, samples: out)
}