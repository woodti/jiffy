import Foundation

/// 指针采样。坐标是录制画面内的点坐标（左上角原点）。
public struct CursorSample: Codable, Sendable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    /// 按下的鼠标键位掩码：1 左键，2 右键。
    public var b: Int
    /// 指针形状 id，对应 `cursors/<id>.png`。
    public var c: String?

    public init(t: Double, x: Double, y: Double, b: Int = 0, c: String? = nil) {
        self.t = t; self.x = x; self.y = y; self.b = b; self.c = c
    }
}

/// 指针形状（点单位）。
public struct CursorShape: Codable, Sendable, Equatable {
    public var id: String
    public var width: Double
    public var height: Double
    public var hotX: Double
    public var hotY: Double

    public init(id: String, width: Double, height: Double, hotX: Double, hotY: Double) {
        self.id = id; self.width = width; self.height = height; self.hotX = hotX; self.hotY = hotY
    }
}

public struct ClickEvent: Codable, Sendable, Equatable {
    public var t: Double
    public var x: Double
    public var y: Double
    /// 0 左键，1 右键。
    public var button: Int

    public init(t: Double, x: Double, y: Double, button: Int) {
        self.t = t; self.x = x; self.y = y; self.button = button
    }
}

public struct KeyEvent: Codable, Sendable, Equatable {
    public var t: Double
    /// 例如「⌘⇧4」。
    public var text: String

    public init(t: Double, text: String) { self.t = t; self.text = text }
}

/// 录制时和画面分开记录的输入轨道，对应 `input.json`。
public struct InputTracks: Codable, Sendable, Equatable {
    public var schemaVersion: Int = 1
    public var cursor: [CursorSample] = []
    public var shapes: [CursorShape] = []
    public var clicks: [ClickEvent] = []
    public var keys: [KeyEvent] = []

    public init(cursor: [CursorSample] = [], shapes: [CursorShape] = [], clicks: [ClickEvent] = [], keys: [KeyEvent] = []) {
        self.cursor = cursor; self.shapes = shapes; self.clicks = clicks; self.keys = keys
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        cursor = try c.decodeIfPresent([CursorSample].self, forKey: .cursor) ?? []
        shapes = try c.decodeIfPresent([CursorShape].self, forKey: .shapes) ?? []
        clicks = try c.decodeIfPresent([ClickEvent].self, forKey: .clicks) ?? []
        keys = try c.decodeIfPresent([KeyEvent].self, forKey: .keys) ?? []
    }

    /// 零相位平滑：前向 + 反向各做一次指数平滑，轨迹不滞后。`strength` 0–1。
    public func smoothedCursor(strength: Double) -> [CursorSample] {
        guard strength > 0.001, cursor.count > 2 else { return cursor }
        let tau = 0.02 + strength * 0.18 // 秒
        func pass(_ s: [CursorSample]) -> [CursorSample] {
            var out = s
            for i in 1..<out.count {
                let dt = max(0, out[i].t - out[i - 1].t)
                // 拖动、点击时不平滑太多，保证点击位置准确
                let a = 1 - exp(-dt / (out[i].b != 0 ? tau * 0.3 : tau))
                out[i].x = out[i - 1].x + (s[i].x - out[i - 1].x) * a
                out[i].y = out[i - 1].y + (s[i].y - out[i - 1].y) * a
            }
            return out
        }
        let forward = pass(cursor)
        let backward = pass(forward.reversed().map { var v = $0; v.t = -v.t; return v })
        return backward.reversed().map { var v = $0; v.t = -v.t; return v }
    }

    /// 某一时刻的指针（在两次采样之间线性插值）。
    public static func sample(_ samples: [CursorSample], at t: Double) -> CursorSample? {
        guard let first = samples.first else { return nil }
        if t <= first.t { return first }
        guard let last = samples.last, t < last.t else { return samples.last }
        var lo = 0, hi = samples.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if samples[mid].t <= t { lo = mid } else { hi = mid }
        }
        let a = samples[lo], b = samples[hi]
        let f = (t - a.t) / max(b.t - a.t, 1e-9)
        return CursorSample(t: t, x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f, b: a.b, c: a.c)
    }

    /// 「有动静」的时刻：指针移动、点击、按键。用于判断等待片段。
    public var activityTimes: [Double] {
        var times: [Double] = []
        var last: CursorSample?
        for s in cursor {
            if let l = last, abs(l.x - s.x) < 0.5, abs(l.y - s.y) < 0.5, l.b == s.b, l.c == s.c { continue }
            times.append(s.t)
            last = s
        }
        times.append(contentsOf: clicks.map(\.t))
        times.append(contentsOf: keys.map(\.t))
        return times.sorted()
    }
}
