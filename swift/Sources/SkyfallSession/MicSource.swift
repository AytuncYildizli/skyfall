import AVFoundation
import CoreAudio
import Foundation
import SkyfallVoice

// ---------------------------------------------------------------------------
// MicSource — AVAudioEngine input tap, per-chunk RMS + 16 kHz resample
//
// The tap runs on the audio thread; everything delivered through `onChunk`
// (level for the waveform, samples for the VAD) is a plain copy.
//
// The input can change while listening (headphones connect, another device is
// chosen): the engine stops then, and is started again on the new one.
//
// A microphone chosen in Settings is used while it is connected. Without it
// the system's input is, until it is back.
// ---------------------------------------------------------------------------

public enum MicError: Error {
    case noInputFormat
}

final class MicSource: @unchecked Sendable {
    let engine = AVAudioEngine()
    /// 16 kHz mono float samples, plus the chunk's RMS level.
    var onChunk: (([Float], Double) -> Void)?
    private var observer: NSObjectProtocol?
    private let restarts = DispatchQueue(label: "skyfall.mic.restart")
    private var stopped = false
    /// The UID of the chosen microphone; nil follows the system.
    private let deviceUID: String?
    private var deviceListener: AudioObjectPropertyListenerBlock?

    init(deviceUID: String? = nil) {
        self.deviceUID = deviceUID
    }

    deinit { removeDeviceListener() }

    func start() throws {
        addDeviceListener()
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // Not on the notifying thread: the engine must not be touched there.
            guard let self else { return }
            restarts.async { self.restart(attemptsLeft: 5) }
        }
        try restarts.sync { try listen() }
    }

    /// The device to listen to; nil leaves the choice to the engine.
    private var wantedDevice: AudioDeviceID? {
        deviceUID.flatMap { AudioInputs.device(uid: $0) ?? AudioInputs.systemDefault() }
    }

    /// An engine set to one device no longer follows the system, and does not
    /// notice that its microphone is back.
    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    private func addDeviceListener() {
        guard deviceUID != nil, deviceListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, !stopped, let wanted = wantedDevice,
                wanted != engine.inputNode.withAUAudioUnit({ $0.deviceID })
            else { return }
            restart(attemptsLeft: 5)
        }
        deviceListener = listener
        for selector in Self.watched {
            var address = AudioInputs.globalAddress(selector)
            AudioObjectAddPropertyListenerBlock(AudioInputs.system, &address, restarts, listener)
        }
    }

    private func removeDeviceListener() {
        guard let listener = deviceListener else { return }
        deviceListener = nil
        for selector in Self.watched {
            var address = AudioInputs.globalAddress(selector)
            AudioObjectRemovePropertyListenerBlock(AudioInputs.system, &address, restarts, listener)
        }
    }

    private func listen() throws {
        // Before the format is read: it is the device's.
        if let wanted = wantedDevice {
            try engine.inputNode.withAUAudioUnit { unit in
                if unit.deviceID != wanted { try unit.setDeviceID(wanted) }
            }
        }
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInputFormat }
        let resampler = MicResampler()
        engine.inputNode.installTap(onBus: 0, bufferSize: 2400, format: nil) { [weak self] buffer, _ in
            guard let (samples, rms) = resampler.convert(buffer) else { return }
            self?.onChunk?(samples, rms)
        }
        engine.prepare()
        try engine.start()
    }

    private func restart(attemptsLeft: Int) {
        guard !stopped else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try listen()
        } catch {
            // A device that is just connecting has no format yet.
            guard attemptsLeft > 0 else { return }
            restarts.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.restart(attemptsLeft: attemptsLeft - 1)
            }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        removeDeviceListener()
        restarts.sync {
            stopped = true
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}

/// Turns the tap's buffers into 16 kHz mono. One owner: the tap's thread.
///
/// The channel is chosen here, not by `AVAudioConverter`: its mixdown of three
/// or more channels is silence, and of two it halves a microphone that is
/// plugged into one of them.
final class MicResampler {
    private static let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!
    private var converter: AVAudioConverter?
    private var channel = 0

    func convert(_ buffer: AVAudioPCMBuffer) -> (samples: [Float], rms: Double)? {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0, buffer.stride == 1 else { return nil }
        let count = Int(buffer.frameLength)
        func level(_ index: Int) -> Double {
            var sum = 0.0
            for frame in 0..<count { sum += Double(data[index][frame]) * Double(data[index][frame]) }
            return (sum / Double(count)).squareRoot()
        }
        let channels = Int(buffer.format.channelCount)
        if channel >= channels { channel = 0 }
        var rms = level(channel)
        // Change only for a clearly louder one: switching between two
        // microphones that hear the same voice would cut it up.
        for other in 0..<channels where other != channel {
            let otherLevel = level(other)
            if otherLevel > 0.001, otherLevel > rms * 4 {
                channel = other
                rms = otherLevel
            }
        }
        let rate = buffer.format.sampleRate
        let samples = Array(UnsafeBufferPointer(start: data[channel], count: count))
        guard abs(rate - 16000) > 1 else { return (samples, rms) }
        if converter?.inputFormat.sampleRate != rate {
            guard let mono = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
            ) else { return nil }
            converter = AVAudioConverter(from: mono, to: Self.target)
        }
        guard let converter,
            let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: buffer.frameLength),
            let output = AVAudioPCMBuffer(
                pcmFormat: Self.target, frameCapacity: AVAudioFrameCount(Double(count) * 16000 / rate) + 16
            )
        else { return nil }
        input.frameLength = buffer.frameLength
        input.floatChannelData![0].update(from: samples, count: count)
        var supplied = false
        converter.convert(to: output, error: nil) { _, status in
            guard !supplied else {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return (Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))), rms)
    }
}
