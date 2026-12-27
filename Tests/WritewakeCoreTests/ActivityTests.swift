import Foundation
import Testing
@testable import WritewakeCore

private func frame(_ start: Date, _ seconds: Double = 30, awake: Double? = nil, written: UInt64,
                   swapPages: UInt64 = 0, sources: [ActivitySource]) -> NativeFrame {
    let end = start.addingTimeInterval(seconds)
    let block = BlockInterval(device: "ssd", start: start, end: end, elapsedSeconds: seconds, bytesRead: 0,
                              bytesWritten: written, readOperations: 0, writeOperations: 1, sleepGap: false)
    return NativeFrame(time: end, intervalStart: start, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                       processes: [], block: [block], elapsedSeconds: seconds, sleepGap: false,
                       swapOutPages: swapPages, awakeSeconds: awake ?? seconds, sources: sources,
                       attributedWriteBytes: sources.reduce(0) { $0 + $1.writtenBytes })
}

@Test func coalitionDeltasCountNewcomersOnlyWhenTheyStartedInside() {
    let result = SourceSampler.deltas(previous: [1: 100, 5: 50, 9: 10], highest: 9,
                                      current: [1: 150, 5: 40, 7: 900, 12: 70, 13: 0])
    // 5 went backwards, 7 is old but newly visible, 13 wrote nothing.
    #expect(result == [1: 50, 12: 70])
}

@Test func versionedToolsUseTheirFolderName() {
    #expect(SourceSampler.serviceName("/Users/x/.local/share/claude/versions/2.1.0") == "claude")
    #expect(SourceSampler.serviceName("/usr/libexec/backupd") == "backupd")
    #expect(SourceSampler.serviceName("/opt/node/v22/bin/node") == "node")
}

@Test func windowActivityKeepsExactTotalsAndAlignedSeries() throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let editor = ActivitySource(name: "Editor", kind: .app, bundle: "example.editor", writtenBytes: 1_500_500)
    let kernel = ActivitySource(name: "macOS kernel", kind: .kernel, writtenBytes: 400_000)
    let frames = [frame(start, written: 2_000_999, swapPages: 2, sources: [editor, kernel]),
                  frame(start.addingTimeInterval(30), written: 600_000, sources: [kernel])]
    let window = try #require(NativeWindow(frames, cadence: 30))
    let activity = try #require(window.activity)
    #expect(activity.ssdBytes == 2_600_999)
    #expect(activity.ssd == [2000, 600])
    #expect(activity.ends == [30, 60])
    #expect(activity.swapBytes == 2 * UInt64(getpagesize()))
    #expect(activity.attributedBytes == 2_300_500)
    #expect(activity.sources.map(\.name) == ["Editor", "macOS kernel"])
    #expect(activity.sources.map(\.series) == [[1500, 0], [400, 400]])
    // Histories written before activity existed still decode.
    var object = try #require(try JSONSerialization.jsonObject(with: JSON.encoder().encode(window)) as? [String: Any])
    object.removeValue(forKey: "activity")
    let old = try JSON.decoder().decode(NativeWindow.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.activity == nil && old.frames == 2)
}

@Test func framesBesideASMARTPollBelongToItsInterval() {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let row = frame(start, written: 1, sources: [])
    // The poll follows its frame by a fraction of a second at each end.
    #expect(row.mostlyInside(start.addingTimeInterval(0.3), start.addingTimeInterval(300.3)))
    #expect(!row.mostlyInside(start.addingTimeInterval(30.3), start.addingTimeInterval(300.3)))
}

@Test func pollsMomentsApartHaveNoRate() throws {
    func sample(_ seconds: Double, units: Int) -> StorageSample {
        let ticks = UInt64((1000 + seconds) * 1e9)
        return StorageSample(machine: "m", device: "d", time: Date(timeIntervalSince1970: 1_800_000_000 + seconds),
                             source: "live", boot: "b", continuous: ticks, awake: ticks,
                             smart: SMART(counters: ["data_units_written": String(units)], passed: true, exitStatus: 0, warnings: []),
                             expectedInterval: 300)
    }
    let interval = try #require(Interval(sample(0, units: 100), sample(0.74, units: 120)))
    #expect(interval.writeBytes == "10240000")
    #expect(interval.writeBytesPerSecond == nil)
    #expect(interval.flags == ["interval too short for a rate"])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["WRITEWAKE_LIVE_SOURCES"] == "1"))
func liveSourcesFollowARealWrite() throws {
    let sampler = NativeSampler()
    _ = try sampler.sample(devices: [])
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data((0..<8_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: file)
    let handle = try FileHandle(forUpdating: file)
    try handle.synchronize()
    let result = try sampler.sample(devices: [])
    // Systems without coalition totals must report nothing rather than zero.
    #expect((result.sources == nil) == (result.attributedWriteBytes == nil))
    guard let sources = result.sources, let total = result.attributedWriteBytes else {
        print("SKIP live write attribution (coalition counters unavailable)")
        return
    }
    #expect(total >= 8_000_000)
    #expect(sources.count <= SourceSampler.retained)
    #expect(sources.allSatisfy { !$0.name.isEmpty })
}
