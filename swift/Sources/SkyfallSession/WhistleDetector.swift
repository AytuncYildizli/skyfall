import Accelerate
import Foundation

// ---------------------------------------------------------------------------
// WhistleDetector — narrowband tonal detector for 1.0–3.2 kHz whistles
//
// Runs on 16 kHz mono float chunks from MicSource. A whistle is a sustained
// (>= 250 ms), smoothly-varying narrowband peak in 1.0–3.2 kHz with high
// peak-to-median SNR and high spectral concentration around the peak bin.
// Broadband room noise, speech formants, low-frequency hum, and short clicks
// do not satisfy all four gates together.
// ---------------------------------------------------------------------------


/// Which pitch band a whistle landed in, by its median peak frequency.
public enum WhistleBand: String, Codable, CaseIterable, Sendable {
    case low, mid, high

    /// `.low` 1000..<1550 Hz, `.mid` 1550..<2150 Hz, `.high` 2150...3200 Hz.
    public static func classify(peakHz: Double) -> WhistleBand {
        if peakHz < 1_550 { return .low }
        if peakHz < 2_150 { return .mid }
        return .high
    }
}

/// One detected whistle: its band and the median peak frequency of its frames.
public struct WhistleEvent: Equatable, Sendable {
    public let band: WhistleBand
    public let peakHz: Double

    public init(band: WhistleBand, peakHz: Double) {
        self.band = band
        self.peakHz = peakHz
    }

    public init(peakHz: Double) {
        self.init(band: .classify(peakHz: peakHz), peakHz: peakHz)
    }
}

public final class WhistleDetector: @unchecked Sendable {
    public struct Config: Sendable {
        public var sampleRate: Double
        public var frameSize: Int
        public var hopSize: Int
        public var minFrequencyHz: Double
        public var maxFrequencyHz: Double
        public var minRMS: Float
        public var minSnrDb: Float
        public var minConcentration: Float
        public var maxStepHz: Double
        public var minDurationMs: Double
        public var cooldownMs: Double

        public init(
            sampleRate: Double = 16_000,
            frameSize: Int = 512,
            hopSize: Int = 256,
            minFrequencyHz: Double = 1_000,
            maxFrequencyHz: Double = 3_200,
            minRMS: Float = 0.008,
            minSnrDb: Float = 20.0,
            minConcentration: Float = 0.42,
            maxStepHz: Double = 300,
            minDurationMs: Double = 250,
            cooldownMs: Double = 1_200
        ) {
            self.sampleRate = sampleRate
            self.frameSize = frameSize
            self.hopSize = hopSize
            self.minFrequencyHz = minFrequencyHz
            self.maxFrequencyHz = maxFrequencyHz
            self.minRMS = minRMS
            self.minSnrDb = minSnrDb
            self.minConcentration = minConcentration
            self.maxStepHz = maxStepHz
            self.minDurationMs = minDurationMs
            self.cooldownMs = cooldownMs
        }
    }

    public let config: Config
    private let fft: vDSP.FFT<DSPSplitComplex>
    private let hann: [Float]
    private var pending: [Float] = []
    private var windowed: [Float]
    private var realIn: [Float]
    private var imagIn: [Float]
    private var realOut: [Float]
    private var imagOut: [Float]
    private var power: [Float]
    private var scratch: [Float]

    private var consecutiveFrames = 0
    private var lastPeakHz: Double?
    private var runPeaks: [Double] = []
    private var samplesProcessed = 0
    private var cooldownUntilSample = 0

    private let requiredFrames: Int
    private let cooldownSamples: Int
    private let lowBin: Int
    private let highBin: Int
    private let binHz: Double

    public init(config: Config = Config()) {
        precondition(config.frameSize > 0 && (config.frameSize & (config.frameSize - 1)) == 0,
                     "frameSize must be a power of two")
        precondition(config.hopSize > 0 && config.hopSize <= config.frameSize,
                     "hopSize must be in 1...frameSize")
        self.config = config
        let log2n = vDSP_Length(round(log2(Double(config.frameSize))))
        guard let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self) else {
            fatalError("WhistleDetector: failed to initialize vDSP.FFT for frameSize=\(config.frameSize)")
        }
        self.fft = fft
        self.hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: config.frameSize, isHalfWindow: false)
        let half = config.frameSize / 2
        self.windowed = [Float](repeating: 0, count: config.frameSize)
        self.realIn = [Float](repeating: 0, count: half)
        self.imagIn = [Float](repeating: 0, count: half)
        self.realOut = [Float](repeating: 0, count: half)
        self.imagOut = [Float](repeating: 0, count: half)
        self.power = [Float](repeating: 0, count: half)
        self.scratch = [Float](repeating: 0, count: half)

        self.binHz = config.sampleRate / Double(config.frameSize)
        self.lowBin = max(1, Int(ceil(config.minFrequencyHz / binHz)))
        self.highBin = min(half - 1, Int(floor(config.maxFrequencyHz / binHz)))
        self.requiredFrames = max(1, Int(ceil((config.minDurationMs / 1000.0) * config.sampleRate / Double(config.hopSize))))
        self.cooldownSamples = Int((config.cooldownMs / 1000.0) * config.sampleRate)
        self.pending.reserveCapacity(config.frameSize * 2)
    }

    /// Reset buffered audio and state (keeps config).
    public func reset() {
        pending.removeAll(keepingCapacity: true)
        consecutiveFrames = 0
        lastPeakHz = nil
        runPeaks.removeAll(keepingCapacity: true)
        samplesProcessed = 0
        cooldownUntilSample = 0
    }

    /// Feed 16 kHz mono float samples. Returns true on the chunk that completes
    /// a sustained narrowband whistle (respecting the cooldown window).
    @discardableResult
    public func process(_ samples: [Float]) -> Bool {
        detect(samples) != nil
    }

    /// Feed 16 kHz mono float samples. Returns the whistle, classified by band,
    /// on the chunk that completes it (respecting the cooldown window).
    public func detect(_ samples: [Float]) -> WhistleEvent? {
        guard !samples.isEmpty else { return nil }
        pending.append(contentsOf: samples)
        var triggered: WhistleEvent?
        var offset = 0
        let n = config.frameSize
        let hop = config.hopSize

        while pending.count - offset >= n {
            samplesProcessed += hop
            if samplesProcessed < cooldownUntilSample {
                consecutiveFrames = 0
                lastPeakHz = nil
                runPeaks.removeAll(keepingCapacity: true)
                offset += hop
                continue
            }

            if let peakHz = detectFrame(at: offset) {
                if let prev = lastPeakHz, abs(peakHz - prev) > config.maxStepHz {
                    consecutiveFrames = 1
                    runPeaks.removeAll(keepingCapacity: true)
                } else {
                    consecutiveFrames += 1
                }
                lastPeakHz = peakHz
                runPeaks.append(peakHz)

                if consecutiveFrames >= requiredFrames {
                    let sorted = runPeaks.sorted()
                    let median = sorted[sorted.count / 2]
                    consecutiveFrames = 0
                    lastPeakHz = nil
                    runPeaks.removeAll(keepingCapacity: true)
                    cooldownUntilSample = samplesProcessed + cooldownSamples
                    triggered = WhistleEvent(peakHz: median)
                }
            } else {
                consecutiveFrames = 0
                lastPeakHz = nil
                runPeaks.removeAll(keepingCapacity: true)
            }
            offset += hop
        }

        if offset > 0 {
            pending.removeFirst(offset)
        }
        return triggered
    }

    /// Returns the detected whistle peak frequency (Hz) if the frame at `offset`
    /// passes RMS, narrowband SNR, and spectral concentration gates; else nil.
    private func detectFrame(at offset: Int) -> Double? {
        let n = config.frameSize
        let half = n / 2

        // 1. RMS gate
        var sumSq: Float = 0
        pending.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_svesq(base + offset, 1, &sumSq, vDSP_Length(n))
        }
        let rms = sqrtf(sumSq / Float(n))
        guard rms >= config.minRMS else { return nil }

        // 2. Apply Hann window and pack even/odd samples for real-to-complex FFT
        pending.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_vmul(base + offset, 1, hann, 1, &windowed, 1, vDSP_Length(n))
        }
        for i in 0..<half {
            realIn[i] = windowed[2 * i]
            imagIn[i] = windowed[2 * i + 1]
        }

        // 3. Forward real FFT (N-point real input packed as N/2 split-complex)
        realIn.withUnsafeMutableBufferPointer { rIn in
            imagIn.withUnsafeMutableBufferPointer { iIn in
                realOut.withUnsafeMutableBufferPointer { rOut in
                    imagOut.withUnsafeMutableBufferPointer { iOut in
                        let splitIn = DSPSplitComplex(realp: rIn.baseAddress!, imagp: iIn.baseAddress!)
                        var splitOut = DSPSplitComplex(realp: rOut.baseAddress!, imagp: iOut.baseAddress!)
                        fft.forward(input: splitIn, output: &splitOut)
                    }
                }
            }
        }

        // 4. Power spectrum for bins 1..<half (skip DC)
        var totalPower: Float = 0
        var peakBin = lowBin
        var peakPower: Float = 0
        for k in 1..<half {
            let re = realOut[k]
            let im = imagOut[k]
            let p = re * re + im * im
            power[k] = p
            totalPower += p
            if k >= lowBin && k <= highBin && p > peakPower {
                peakPower = p
                peakBin = k
            }
        }
        guard totalPower > 1e-12, peakPower > 0 else { return nil }

        // 5. Spectral concentration in +/- 2 bins around peak
        let cLo = max(1, peakBin - 2)
        let cHi = min(half - 1, peakBin + 2)
        var tonalPower: Float = 0
        for k in cLo...cHi {
            tonalPower += power[k]
        }
        let concentration = tonalPower / totalPower
        guard concentration >= config.minConcentration else { return nil }

        // 6. Tonal-to-median SNR across 125 Hz .. 7500 Hz (bins 4..<half-16)
        let mLo = min(4, half - 1)
        let mHi = max(mLo + 1, half - 16)
        let mCount = mHi - mLo
        for i in 0..<mCount {
            scratch[i] = power[mLo + i]
        }
        scratch[0..<mCount].sort()
        let medianPower = max(scratch[mCount / 2], 1e-12)
        let snrDb = 10.0 * log10f(peakPower / medianPower)
        guard snrDb >= config.minSnrDb else { return nil }

        return Double(peakBin) * binHz
    }
}
