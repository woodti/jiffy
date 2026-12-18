import Foundation

/// 导出的一帧：取源视频哪个时刻、显示多久。
public struct OutputFrame: Sendable, Equatable {
    public var sourceTime: Double
    public var duration: Double

    public init(sourceTime: Double, duration: Double) {
        self.sourceTime = sourceTime; self.duration = duration
    }
}

/// 源时间 → 输出时间的分段映射（裁剪 + 去等待）。
public struct TimeMap: Sendable, Equatable {
    public struct Segment: Sendable, Equatable {
        public var sourceStart: Double
        public var sourceEnd: Double
        public var outputStart: Double
        public var outputLength: Double
    }

    public var segments: [Segment]
    public var outputDuration: Double { segments.last.map { $0.outputStart + $0.outputLength } ?? 0 }

    /// 输出时间对应的源时间。等待片段被压缩时，在片段内线性映射（画面本来就不变）。
    public func sourceTime(at out: Double) -> Double {
        guard let first = segments.first else { return 0 }
        if out <= first.outputStart { return first.sourceStart }
        var lo = 0, hi = segments.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if segments[mid].outputStart <= out { lo = mid } else { hi = mid - 1 }
        }
        let s = segments[lo]
        let f = s.outputLength > 0 ? min(1, (out - s.outputStart) / s.outputLength) : 0
        return s.sourceStart + (s.sourceEnd - s.sourceStart) * f
    }

    /// 源时间对应的输出时间（用于编辑器播放头）。
    public func outputTime(at src: Double) -> Double {
        for s in segments where src <= s.sourceEnd {
            if src <= s.sourceStart { return s.outputStart }
            let f = (src - s.sourceStart) / max(s.sourceEnd - s.sourceStart, 1e-9)
            return s.outputStart + s.outputLength * f
        }
        return outputDuration
    }
}

public enum Timeline {
    /// 根据画面变化时刻和输入动静，生成裁剪 + 去等待后的时间映射。
    public static func timeMap(duration: Double, frameTimes: [Double], activityTimes: [Double], edits: EditState) -> TimeMap {
        let start = max(0, min(edits.trimStart, duration))
        let end = max(start, min(edits.trimEnd ?? duration, duration))
        guard end > start else {
            return TimeMap(segments: [.init(sourceStart: start, sourceEnd: start, outputStart: 0, outputLength: 0)])
        }
        guard edits.idleTrim else {
            return TimeMap(segments: [.init(sourceStart: start, sourceEnd: end, outputStart: 0, outputLength: end - start)])
        }
        var events = (frameTimes + activityTimes).filter { $0 > start && $0 < end }
        events.append(start)
        events.append(end)
        events.sort()

        var segments: [TimeMap.Segment] = []
        var out = 0.0
        var runStart = events[0]
        var prev = events[0]
        func flushRun(to t: Double) {
            if t > runStart {
                segments.append(.init(sourceStart: runStart, sourceEnd: t, outputStart: out, outputLength: t - runStart))
                out += t - runStart
            }
        }
        for t in events.dropFirst() {
            let gap = t - prev
            if gap > edits.idleThreshold {
                // 等待片段：前面正常播放的部分先收尾，再把这段压缩成 idleKeep 秒
                flushRun(to: prev)
                let keep = min(edits.idleKeep, gap)
                segments.append(.init(sourceStart: prev, sourceEnd: t, outputStart: out, outputLength: keep))
                out += keep
                runStart = t
            }
            prev = t
        }
        flushRun(to: end)
        if segments.isEmpty {
            segments.append(.init(sourceStart: start, sourceEnd: end, outputStart: 0, outputLength: end - start))
        }
        return TimeMap(segments: segments)
    }

    /// 生成导出帧列表：裁剪 → 去等待 → 变速 → 按帧率采样 → 循环模式。
    public static func frames(duration: Double, frameTimes: [Double], activityTimes: [Double],
                              edits: EditState, fps: Int) -> [OutputFrame] {
        let map = timeMap(duration: duration, frameTimes: frameTimes, activityTimes: activityTimes, edits: edits)
        let speed = max(0.05, edits.speed)
        let total = map.outputDuration / speed
        let step = 1.0 / Double(max(1, fps))
        var forward: [OutputFrame] = []
        if total < step {
            forward = [OutputFrame(sourceTime: map.sourceTime(at: 0), duration: max(total, step))]
        } else {
            let n = Int((total / step).rounded(.up))
            for i in 0..<n {
                let tOut = Double(i) * step
                let d = min(step, total - tOut)
                if d < step * 0.25, !forward.isEmpty { forward[forward.count - 1].duration += d; continue }
                forward.append(OutputFrame(sourceTime: map.sourceTime(at: tOut * speed), duration: d))
            }
        }
        switch edits.loop {
        case .forward:
            return forward
        case .reverse:
            return reversed(forward)
        case .pingpong:
            guard forward.count > 2 else { return forward }
            return forward + Array(reversed(forward).dropFirst().dropLast())
        }
    }

    /// 倒放：源时刻倒序，每帧时长跟着倒序。
    private static func reversed(_ frames: [OutputFrame]) -> [OutputFrame] {
        let times = frames.map(\.sourceTime).reversed()
        let durations = frames.map(\.duration).reversed()
        return zip(times, durations).map { OutputFrame(sourceTime: $0, duration: $1) }
    }
}
