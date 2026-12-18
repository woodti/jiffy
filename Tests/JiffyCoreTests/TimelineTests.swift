import XCTest
@testable import JiffyCore

final class TimelineTests: XCTestCase {
    func testPlainSamplingCoversDuration() {
        var e = EditState(); e.idleTrim = false
        let frames = Timeline.frames(duration: 2, frameTimes: [0], activityTimes: [], edits: e, fps: 10)
        XCTAssertEqual(frames.count, 20)
        XCTAssertEqual(frames.map(\.duration).reduce(0, +), 2, accuracy: 1e-9)
        XCTAssertEqual(frames.last!.sourceTime, 1.9, accuracy: 1e-9)
    }

    func testTrimAndSpeed() {
        var e = EditState(); e.idleTrim = false; e.trimStart = 1; e.trimEnd = 3; e.speed = 2
        let frames = Timeline.frames(duration: 5, frameTimes: [], activityTimes: [], edits: e, fps: 10)
        XCTAssertEqual(frames.map(\.duration).reduce(0, +), 1, accuracy: 1e-9)
        XCTAssertEqual(frames.first!.sourceTime, 1, accuracy: 1e-9)
        XCTAssertEqual(frames[1].sourceTime, 1.2, accuracy: 1e-9)
    }

    func testIdleGapIsCompressed() {
        // 0–1 秒有动静，1–6 秒完全静止，6–7 秒又有动静
        var e = EditState(); e.idleThreshold = 1; e.idleKeep = 0.4
        let active = stride(from: 0.0, through: 1.0, by: 0.1).map { $0 } + stride(from: 6.0, through: 7.0, by: 0.1).map { $0 }
        let map = Timeline.timeMap(duration: 7, frameTimes: active, activityTimes: [], edits: e)
        XCTAssertEqual(map.outputDuration, 1 + 0.4 + 1, accuracy: 0.05)
        XCTAssertEqual(map.sourceTime(at: 0.5), 0.5, accuracy: 1e-6)
        XCTAssertEqual(map.sourceTime(at: 1.4 + 0.5), 6.5, accuracy: 0.05)
        XCTAssertEqual(map.outputTime(at: 6.5), 1.9, accuracy: 0.05)
    }

    func testCursorActivityKeepsSegment() {
        // 画面静止，但指针在动：不应算等待
        var e = EditState(); e.idleThreshold = 1
        let cursor = stride(from: 0.0, through: 5.0, by: 0.05).map { $0 }
        let map = Timeline.timeMap(duration: 5, frameTimes: [0], activityTimes: cursor, edits: e)
        XCTAssertEqual(map.outputDuration, 5, accuracy: 0.01)
    }

    func testPingPongAndReverse() {
        var e = EditState(); e.idleTrim = false; e.loop = .pingpong
        let f = Timeline.frames(duration: 0.5, frameTimes: [], activityTimes: [], edits: e, fps: 10)
        XCTAssertEqual(f.map(\.sourceTime).map { ($0 * 10).rounded() }, [0, 1, 2, 3, 4, 3, 2, 1])
        e.loop = .reverse
        let r = Timeline.frames(duration: 0.5, frameTimes: [], activityTimes: [], edits: e, fps: 10)
        XCTAssertEqual(r.map(\.sourceTime).map { ($0 * 10).rounded() }, [4, 3, 2, 1, 0])
    }

    func testCursorSmoothingKeepsEndpointsAndReducesJitter() {
        var samples: [CursorSample] = []
        for i in 0..<100 { samples.append(CursorSample(t: Double(i) / 60, x: Double(i), y: i % 2 == 0 ? 0 : 6)) }
        let tracks = InputTracks(cursor: samples)
        let smooth = tracks.smoothedCursor(strength: 0.8)
        func jitter(_ s: [CursorSample]) -> Double { zip(s, s.dropFirst()).map { abs($0.y - $1.y) }.reduce(0, +) }
        XCTAssertLessThan(jitter(smooth), jitter(samples) * 0.3)
        XCTAssertEqual(InputTracks.sample(samples, at: 0.5)!.x, 30, accuracy: 0.01)
    }
}

final class ModelTests: XCTestCase {
    func testOldProjectWithoutNewFieldsDecodes() throws {
        // 只有必需字段的旧数据也能读，缺的字段用默认值
        let json = """
        {"id":"\(UUID().uuidString)","duration":3,"pixelWidth":800,"pixelHeight":600,
         "source":{"kind":"region","rect":{"x":0,"y":0,"width":400,"height":300},"scale":2},
         "futureField":{"a":1}}
        """
        let p = try ProjectBundle.decoder.decode(Project.self, from: Data(json.utf8))
        XCTAssertEqual(p.schemaVersion, 1)
        XCTAssertEqual(p.export.fps, 15)
        XCTAssertTrue(p.edits.idleTrim)
        XCTAssertEqual(p.outputSize(for: p.export).width, 400)
    }

    func testPatchClampsValues() {
        let p = Project(title: "t", duration: 10, pixelWidth: 100, pixelHeight: 100,
                        source: CaptureSource(kind: .region, rect: Rect(x: 0, y: 0, width: 100, height: 100), scale: 1),
                        hasCursorTrack: false, hasKeyTrack: false)
        var patch = EditPatch()
        patch.speed = 100; patch.trimStart = -5; patch.trimEnd = 50; patch.fps = 0; patch.maxBytes = 10
        let q = patch.apply(to: p)
        XCTAssertEqual(q.edits.speed, 4)
        XCTAssertEqual(q.edits.trimStart, 0)
        XCTAssertEqual(q.edits.trimEnd, 10)
        XCTAssertEqual(q.export.fps, 1)
        XCTAssertEqual(q.export.maxBytes, 10_000)
    }

    func testByteSizeParsing() {
        XCTAssertEqual(parseByteSize("10MB"), 10_000_000)
        XCTAssertEqual(parseByteSize("2.5 mb"), 2_500_000)
        XCTAssertEqual(parseByteSize("500k"), 500_000)
        XCTAssertEqual(parseByteSize("1234"), 1234)
        XCTAssertNil(parseByteSize("abc"))
    }

    func testBundleSaveLoadAndCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jiffy-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let lib = Library(root: root)
        let b = try lib.newBundle()
        var p = Project(title: "旧", createdAt: Date(timeIntervalSince1970: 1_700_000_000), duration: 1, pixelWidth: 10, pixelHeight: 10,
                        source: CaptureSource(kind: .region, rect: Rect(x: 0, y: 0, width: 10, height: 10), scale: 1),
                        hasCursorTrack: true, hasKeyTrack: false)
        try b.save(p)
        try b.save(InputTracks(cursor: [CursorSample(t: 0, x: 1, y: 2)]))
        XCTAssertEqual(try b.loadProject(), p)
        XCTAssertEqual(b.loadTracks()?.cursor.count, 1)
        XCTAssertEqual(lib.list().count, 1)
        p.starred = true
        try b.save(p)
        XCTAssertEqual(lib.cleanup(olderThanDays: 30), 0, "收藏的不清理")
    }
}
