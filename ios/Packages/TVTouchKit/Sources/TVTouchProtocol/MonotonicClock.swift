import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Source of the Sensor's monotonic microsecond clock.
///
/// protocol.md §4 / DECISIONS P10: `ts` of every TCP message and `captureTimeUs` of every UDP
/// packet use the *same* monotonic clock. On Apple platforms this is the mach host clock
/// (`mach_absolute_time`), which is also the clock behind `CMClockGetHostTimeClock()` — the
/// clock that `AVCaptureSession.synchronizationClock` reports sample-buffer timestamps on.
/// `CLOCK_UPTIME_RAW` returns exactly `mach_absolute_time()` converted to nanoseconds.
// Source: https://developer.apple.com/documentation/kernel/1462446-mach_absolute_time
// Source: man clock_gettime(3) on macOS: "CLOCK_UPTIME_RAW ... identical to the result of
//         mach_absolute_time() after the appropriate mach_timebase conversion is applied."
public protocol MonotonicClock: Sendable {
    /// Current time in microseconds.
    func nowUs() -> UInt64
}

/// The system monotonic clock (mach host time on Apple, `CLOCK_MONOTONIC` elsewhere).
public struct SystemMonotonicClock: MonotonicClock {
    public init() {}

    @inline(__always)
    public func nowUs() -> UInt64 {
        #if canImport(Darwin)
        return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1_000
        #else
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) * 1_000_000 + UInt64(ts.tv_nsec) / 1_000
        #endif
    }
}

/// A manually driven clock for tests and replay.
public final class ManualClock: MonotonicClock, @unchecked Sendable {
    private var value: UInt64
    private let lock = SimpleLock()

    public init(startUs: UInt64 = 0) { value = startUs }

    public func nowUs() -> UInt64 { lock.withLock { value } }

    public func advance(byUs delta: UInt64) { lock.withLock { value += delta } }

    public func set(_ us: UInt64) { lock.withLock { value = us } }
}

/// Minimal portable lock used by a few reference types (wraps `NSLock`, which is
/// available on every platform Foundation supports).
public final class SimpleLock: @unchecked Sendable {
    private let lock = NSLock()

    public init() {}

    @inline(__always)
    public func withLock<R>(_ body: () throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
