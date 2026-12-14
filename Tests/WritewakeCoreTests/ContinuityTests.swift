import Foundation
import Testing
@testable import WritewakeCore

private func attempt(_ seconds: UInt64, _ units: Int?, boot: String = "boot",
                     awake: UInt64? = nil, device: String = "disk", error: Bool = false) -> StorageSample {
    var counters = ["host_writes": String(seconds), "data_units_read": String(2 * seconds), "temperature": "27"]
    counters["data_units_written"] = units.map(String.init)
    return StorageSample(machine: "fixture", device: device, time: Date(timeIntervalSince1970: Double(seconds)),
                         source: "live", boot: boot, continuous: seconds * 1_000_000_000,
                         awake: (awake ?? seconds) * 1_000_000_000,
                         smart: error ? nil : SMART(counters: counters, exitStatus: 4, warnings: []),
                         issue: error ? "SMART command timed out" : nil, expectedInterval: 300)
}

@Test func partialWriteAttemptsBridgeOnceAndKeepOnlyEligiblePeak() throws {
    let rows = [attempt(0, 5), attempt(80, nil), attempt(120, nil, error: true), attempt(200, nil),
                attempt(300, 10005), attempt(600, 10008)]
    let report = try #require(Reports.summarize(rows).first)
    #expect(report.intervals.count == 2)
    #expect(report.observedWriteBytes == "5121536000")
    let bridge = report.intervals[0]
    #expect(bridge.start == rows[0].time && bridge.end == rows[4].time)
    #expect(bridge.end == report.intervals[1].start)
    #expect(bridge.readBytes == "307200000")
    #expect(bridge.writeCommands == "300")
    #expect(bridge.writeBytesPerSecond == nil)
    #expect(bridge.flags.contains("intervening SMART write counter unavailable"))
    #expect(report.qualifiedPeakBytesPerSecond == 5120)
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1))
    #expect(detector.smart(bridge, device: "disk").isEmpty)
    #expect(detector.smart(report.intervals[1], device: "disk").count == 1)
    let limited = try #require(Reports.summarize(rows, since: rows[1].time).first)
    #expect(limited.observedWriteBytes == "1536000")
    #expect(limited.intervals.count == 1)
}

@Test func partialSMARTPreservesStandaloneReadEvidence() throws {
    let report = try #require(Reports.summarize([attempt(0, nil), attempt(300, nil)]).first)
    #expect(report.latestSMART?.smart?.counters["temperature"] == "27")
    #expect(report.intervals.first?.readBytes == "307200000")
    #expect(report.observedWriteBytes == nil)
    #expect(report.qualifiedPeakBytesPerSecond == nil)
}

@Test func partialResetAndNamespaceChangesBreakOnlyAffectedCounters() throws {
    var partial = attempt(600, nil)
    partial.smart?.counters["host_writes"] = "1"
    let rows = [attempt(300, 10), partial, attempt(900, 12)]
    let interval = try #require(Reports.summarize(rows).first?.intervals.first)
    #expect(interval.writeBytes == "1024000")
    #expect(interval.readBytes == "614400000")
    #expect(interval.writeCommands == nil && interval.averageWriteCommandBytes == nil)
    #expect(interval.flags.contains("counter decreased: host_writes"))
    var changed = rows
    for index in changed.indices { changed[index].smart?.namespace = index == 1 ? 2 : 1 }
    #expect(Reports.summarize(changed).first?.observedWriteBytes == nil)
}

@Test func partialBridgesRespectResetIdentityBootAndSleep() throws {
    let rows = [attempt(0, 100), attempt(300, nil), attempt(600, 10), attempt(900, 12)]
    let reset = try #require(Reports.summarize(rows).first)
    #expect(reset.intervals.first?.flags.contains("counter decreased: data_units_written") == true)
    #expect(reset.observedWriteBytes == "1024000")
    let split = Reports.summarize([rows[0], rows[1], attempt(600, 200, device: "replacement")])
    #expect(split.count == 2 && split.allSatisfy { $0.observedWriteBytes == nil })
    let reboot = try #require(Reports.summarize([rows[0], rows[1], attempt(600, 200, boot: "new")]).first)
    #expect(reboot.observedWriteBytes == "51200000")
    #expect(reboot.intervals.first?.flags.contains("boot continuity unknown or changed") == true)
    #expect(reboot.qualifiedPeakBytesPerSecond == nil)
    let gap = try #require(Reports.summarize([rows[0], rows[1], attempt(700, 200, awake: 320)]).first)
    #expect(gap.observedWriteBytes == "51200000")
    #expect(gap.intervals.first?.flags.contains("sampling gap or unknown elapsed time") == true)
    #expect(gap.intervals.first?.flags.contains("sleep gap") == true)
    #expect(gap.qualifiedPeakBytesPerSecond == nil)
}

@Test func skippedWritesNeverTrainCommandBaseline() throws {
    var chain = SMARTWriteChain()
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1e30))
    _ = chain.observe(attempt(0, 0))
    _ = chain.observe(attempt(100, nil))
    for n in 1...24 {
        let next = chain.observe(attempt(UInt64(n * 300), n))
        let interval = try #require(next)
        #expect(detector.smart(interval, device: "disk").isEmpty)
    }
    // Only 23 eligible intervals have been observed.
    let beforeBaseline = chain.observe(attempt(7500, 100))
    let early = try #require(beforeBaseline)
    #expect(detector.smart(early, device: "disk").isEmpty)
    let afterBaseline = chain.observe(attempt(7800, 200))
    let later = try #require(afterBaseline)
    let rule = try #require(detector.smart(later, device: "disk").first)
    #expect(rule.rule == "smart-command-size" && rule.baselineObservations == 24)
}

@Test func partialSMARTArchiveRoundTripKeepsLiveAndImportedSeriesSeparate() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory)
    let rows = [attempt(0, 10), attempt(300, nil), attempt(600, 15)]
    try history.append(rows)
    let encoded = try JSON.encoder().encode(HistoryExport(history.read()))
    let archive = try JSON.decoder().decode(HistoryExport.self, from: encoded)
    #expect(archive.measurements[1].smart?.counters["data_units_written"] == nil)
    #expect(archive.measurements[1].smart?.counters["host_writes"] == "300")
    var imports = archive.measurements
    for index in imports.indices { imports[index].source = "writewake-export" }
    #expect(try history.append(imports) == 3)
    #expect(try history.append(imports) == 0)
    let report = try #require(Reports.summarize(history.read()).first)
    #expect(report.importedCheckpoints == 3)
    #expect(report.intervals.count == 1)
    #expect(report.observedWriteBytes == "2560000")
    #expect(Reports.summarize(imports).first?.observedWriteBytes == nil)
}

@Test func collectorRestartRetainsDeviceEvidenceAndResetsRateEligibility() throws {
    var first = attempt(0, 1)
    var second = attempt(142, 5001)
    var third = attempt(442, 5004)
    first.collectorSession = UUID()
    second.collectorSession = UUID()
    third.collectorSession = second.collectorSession
    let encoded = try JSON.encoder().encode(HistoryExport([first, second, third]))
    let restored = try JSON.decoder().decode(HistoryExport.self, from: encoded)
    let report = try #require(Reports.summarize(restored.measurements).first)
    #expect(report.observedWriteBytes == "2561536000")
    #expect(report.intervals.count == 2)
    let boundary = try #require(report.intervals.first)
    #expect(boundary.flags.contains("collector session changed"))
    #expect(boundary.writeBytesPerSecond == nil)
    #expect(report.qualifiedPeakBytesPerSecond == 5120)
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1))
    #expect(detector.smart(boundary, device: "disk").isEmpty)
    first.collectorSession = nil
    #expect(Interval(first, second)?.writeBytesPerSecond == nil)
    second.collectorSession = nil
    #expect(Interval(first, second)?.writeBytesPerSecond != nil)
    second.awake = nil
    #expect(Interval(first, second)?.writeBytesPerSecond == nil)
    second.awake = 150_000_000_000
    #expect(Interval(first, second)?.writeBytesPerSecond == nil)
}

@Test func smartFreshnessRequiresEveryExpectedDevice() {
    let a = attempt(300, 0)
    let b = attempt(300, 12, device: "second")
    #expect(StorageSample.completePoll([a, b], expectedDevices: 2))
    #expect(!StorageSample.completePoll([a], expectedDevices: 2))
    #expect(!StorageSample.completePoll([a, a], expectedDevices: 2))
    #expect(!StorageSample.completePoll([a, attempt(300, nil, device: "second")], expectedDevices: 2))
    #expect(!StorageSample.completePoll([], expectedDevices: 0))
}
