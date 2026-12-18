import Foundation
import CoreMedia

/// 录制时钟：以主机时钟为准（和 ScreenCaptureKit 的帧时间戳同源），支持暂停。
public final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var start: Double = 0
    private var pausedAt: Double?
    private var pausedTotal: Double = 0

    public init() {}

    static func hostNow() -> Double {
        CMClockGetTime(CMClockGetHostTimeClock()).seconds
    }

    public func begin() {
        lock.lock(); defer { lock.unlock() }
        start = Self.hostNow(); pausedAt = nil; pausedTotal = 0
    }

    public var isPaused: Bool {
        lock.lock(); defer { lock.unlock() }
        return pausedAt != nil
    }

    public func pause() {
        lock.lock(); defer { lock.unlock() }
        if pausedAt == nil { pausedAt = Self.hostNow() }
    }

    public func resume() {
        lock.lock(); defer { lock.unlock() }
        if let p = pausedAt { pausedTotal += Self.hostNow() - p; pausedAt = nil }
    }

    /// 当前录制时间（秒，扣除暂停）。
    public func now() -> Double {
        lock.lock(); defer { lock.unlock() }
        let t = pausedAt ?? Self.hostNow()
        return max(0, t - start - pausedTotal)
    }

    /// 把主机时间换成录制时间；暂停中或早于开始返回 nil。
    public func convert(hostSeconds: Double) -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard pausedAt == nil else { return nil }
        let t = hostSeconds - start - pausedTotal
        return t >= 0 ? t : nil
    }
}
