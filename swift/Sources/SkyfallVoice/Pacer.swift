import Darwin
import Foundation

// ---------------------------------------------------------------------------
// Pacer — feed samples in 20 ms chunks at real time, like a live microphone
// ---------------------------------------------------------------------------

/// Mach-based monotonic clock in milliseconds.
public func uptimeMs() -> Double {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    let nanos = mach_absolute_time()
    return Double(nanos) * Double(info.numer) / Double(info.denom) / 1_000_000
}

public struct ChunkPacer {
    /// Samples per chunk (320 = 20 ms at 16 kHz).
    public let chunkSamples: Int
    /// Called with each chunk right before it is handed to the candidate;
    /// `feedStartMs` is the clock reading just before the call.
    public let onChunk: (_ chunk: ArraySlice<Float>, _ feedStartMs: Double) -> Void

    public init(chunkSamples: Int = 320, onChunk: @escaping (ArraySlice<Float>, Double) -> Void) {
        self.chunkSamples = chunkSamples
        self.onChunk = onChunk
    }

    /// Feed `samples` paced at real time. Returns, per chunk index, the feed
    /// start time in ms (relative to the first chunk), so callers can map a
    /// sample index to the moment its chunk was accepted.
    @discardableResult
    public func run(_ samples: [Float]) -> [Double] {
        var feedTimes = [Double]()
        feedTimes.reserveCapacity((samples.count + chunkSamples - 1) / chunkSamples)
        let start = uptimeMs()
        var offset = 0
        var chunkIndex = 0
        while offset < samples.count {
            let end = min(offset + chunkSamples, samples.count)
            let feedStart = uptimeMs()
            feedTimes.append(feedStart - start)
            onChunk(samples[offset..<end], feedStart - start)
            offset = end
            chunkIndex += 1
            // Sleep until the next chunk's deadline; the first chunk of a file
            // is fed immediately.
            let deadline = start + Double(chunkIndex) * 20.0
            let now = uptimeMs()
            let sleepMs = deadline - now
            if sleepMs > 0.5 {
                usleep(useconds_t((sleepMs - 0.3) * 1000))
            }
        }
        return feedTimes
    }
}

// ---------------------------------------------------------------------------
// Process metrics — RSS and CPU
// ---------------------------------------------------------------------------

public struct ProcessMetrics {
    static func taskInfo<Result>(_ flavor: task_flavor_t, _ info: inout Result) -> Bool {
        var count = mach_msg_type_number_t(MemoryLayout<Result>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, flavor, $0, &count)
            }
        }
        return result == KERN_SUCCESS
    }

    /// Resident size in MiB.
    public static func residentMiB() -> Double {
        var info = task_basic_info()
        guard taskInfo(task_flavor_t(TASK_BASIC_INFO), &info) else { return 0 }
        return Double(info.resident_size) / (1024 * 1024)
    }

    /// Physical footprint in MiB (what the compressor/ANE buffers count
    /// toward); falls back to resident size.
    public static func footprintMiB() -> Double {
        var info = task_vm_info_data_t()
        guard taskInfo(task_flavor_t(TASK_VM_INFO), &info) else { return residentMiB() }
        return Double(info.phys_footprint) / (1024 * 1024)
    }

    /// Process CPU time (user + system) in seconds.
    public static func cpuSeconds() -> Double {
        var resource = rusage()
        getrusage(RUSAGE_SELF, &resource)
        let user = Double(resource.ru_utime.tv_sec) + Double(resource.ru_utime.tv_usec) / 1_000_000
        let system = Double(resource.ru_stime.tv_sec) + Double(resource.ru_stime.tv_usec) / 1_000_000
        return user + system
    }
}