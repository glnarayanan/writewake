import Foundation
import Testing
@testable import WritewakeCore

/// Builds a small history the way the watcher does: an SSD counter every five minutes and
/// thirty-second driver points with sources.
final class Lab {
    static let zone = TimeZone(identifier: "UTC")!
    static let midnight = Date(timeIntervalSince1970: 1_800_057_600)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let history: History
    private var units = 1_000_000
    private var awakeOffset = 0.0
    private var swapouts: UInt64 = 0

    init() throws { history = try History(directory: directory, compactIfNew: true) }
    deinit { try? FileManager.default.removeItem(at: directory) }

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        midnight.addingTimeInterval(Double(day * 86400 + hour * 3600 + minute * 60))
    }

    func sample(_ time: Date, boot: String = "boot", counters: [String: String] = [:], passed: Bool = true, ticksAt: Date? = nil,
                expected: Double = 300) -> StorageSample {
        let ticks = (ticksAt ?? time).timeIntervalSince(Self.at(-40, 0))
        let system = SystemMetrics(pageSize: 16_384, vm: ["swapouts": swapouts], os: "fixture", architecture: "arm64")
        var values = ["data_units_written": String(units), "percentage_used": "2"]
        values.merge(counters) { $1 }
        return StorageSample(machine: history.machine, device: "ssd", time: time, source: "live", boot: boot,
                             continuous: UInt64(ticks * 1e9), awake: UInt64((ticks - awakeOffset) * 1e9),
                             smart: SMART(counters: values, passed: passed, exitStatus: 0, warnings: [], model: "Fixture SSD"),
                             system: system, expectedInterval: expected)
    }

    /// Five minutes of activity. `sleep` puts the Mac to sleep first.
    func stretch(from start: Date, bytes: UInt64, swap: UInt64 = 0, sleep: Double = 0,
                 sources: [ActivitySource] = [], timeline: Bool = true, missed: UInt64 = 0) throws {
        let end = start.addingTimeInterval(300)
        units += Int(missed / 512_000)
        if sleep > 0 { try history.append([sample(start.addingTimeInterval(-sleep))]); awakeOffset += sleep }
        else { try history.append([sample(start)]) }
        units += Int(bytes / 512_000)
        swapouts += swap / 16_384
        guard timeline else { try history.append([sample(end)]); return }
        let frames = (0..<10).map { index -> NativeFrame in
            let from = start.addingTimeInterval(Double(index) * 30), to = from.addingTimeInterval(30)
            let block = BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0, bytesWritten: bytes / 10,
                                      readOperations: 0, writeOperations: 1, sleepGap: false)
            return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                               processes: [], block: [block], elapsedSeconds: 30, sleepGap: false,
                               swapOutPages: swap / 10 / UInt64(getpagesize()), awakeSeconds: 30,
                               sources: sources.map { var row = $0; row.writtenBytes /= 10; return row },
                               attributedWriteBytes: sources.reduce(0) { $0 + $1.writtenBytes } / 10)
        }
        try history.append([sample(end)], nativeWindow: NativeWindow(frames, cadence: 30))
    }

    /// An hour merged into one reading, as pruning does.
    func hour(endingAt end: Date, bytes: UInt64) throws {
        units += Int(bytes / 512_000)
        try history.append([sample(end, expected: 3600)])
    }

    func quietDays(_ days: ClosedRange<Int>, bytes: UInt64 = 1_000_000_000) throws {
        for day in days {
            for index in 0..<4 { try stretch(from: Self.at(day, 9 + index), bytes: bytes / 4, sources: [browser(bytes / 4)]) }
        }
    }

    func browser(_ bytes: UInt64) -> ActivitySource { ActivitySource(name: "Safari", kind: .app, bundle: "example.browser", writtenBytes: bytes) }

    func insights(now: Date) throws -> Insights {
        try Insights(history, directory: directory, readable: Readable(timeZone: Self.zone), now: now,
                     clock: PilotClock(boot: "boot", awake: now.timeIntervalSince(Self.at(-40, 0)) - awakeOffset, wall: now))
    }
}

@Test func burstAfterWakeIsExplainedFromCompleteEvidence() throws {
    let lab = try Lab()
    try lab.quietDays(0...5)
    let start = Lab.at(6, 14, 5)
    let kernel = ActivitySource(name: "macOS kernel", kind: .kernel, writtenBytes: 4_000_000_000)
    let index = ActivitySource(name: "mds_stores", kind: .system, writtenBytes: 1_000_000_000)
    let editor = ActivitySource(name: "Example Editor", kind: .app, bundle: "example.editor", writtenBytes: 5_000_000_000)
    try lab.stretch(from: start, bytes: 10_000_000_000, swap: 3_000_000_000, sleep: 3600, sources: [kernel, index, editor])
    let insights = try lab.insights(now: Lab.at(6, 15))
    let event = try #require(insights.events.last)
    #expect(insights.events.count == 1 && event.id.hasSuffix("-1405"))
    #expect(event.afterWake && !event.ongoing)
    #expect(event.topSources == ["Example Editor", "Spotlight"])

    let result = try insights.investigate(event)
    #expect(result.coverage.completeAttribution)
    #expect(result.attributionConfidence == .high)
    #expect(result.timeline.contains { $0.awakeSeconds == 30 && $0.sources.first?.name == "Example Editor" })
    // Swap is part of the kernel's bytes and must be neither counted twice nor lost.
    let swap = try #require(result.swapBytes)
    #expect(abs(Double(swap) - 3e9) < 2e6)
    let filesystem = try #require(result.contributors.first { $0.kind == .kernel })
    #expect(abs(Double(filesystem.writtenBytes) - 1e9) < 2e6)
    #expect(try #require(result.unexplainedBytes) < 5_000_000)
    #expect(result.contributors.first?.firstSeenHere == true)
    #expect(result.contributors.first { $0.name == "Spotlight" }?.firstSeenHere == false)
    #expect(Set(result.findings.map(\.topic)).isSuperset(of: [.size, .memory, .wake, .indexing, .newApp, .pattern]))
    #expect(result.findings.filter { [.wake, .newApp].contains($0.topic) }.allSatisfy { $0.basis == "inferred" })
    #expect(!result.findings.contains { $0.topic == .gap })
    #expect(result.level == .veryHigh)
}

@Test func nearbyBurstsFormOneEventAndDistantOnesDoNot() throws {
    let lab = try Lab()
    for minute in [0, 5, 15] { try lab.stretch(from: Lab.at(0, 10, minute), bytes: 3_000_000_000) }
    try lab.stretch(from: Lab.at(0, 12), bytes: 3_000_000_000)
    // Busy, but too small to report.
    try lab.stretch(from: Lab.at(0, 14), bytes: 1_800_000_000)
    let insights = try lab.insights(now: Lab.at(0, 15))
    #expect(insights.events.map { insights.readable.time($0.start) } == ["10:00", "12:00"])
    // SMART counts units of 512,000 bytes, so each stretch rounds down.
    #expect(insights.events.first?.writtenBytes == 3 * (3_000_000_000 / 512_000) * 512_000)
    #expect(insights.event("10:12")?.id == insights.events.first?.id)
    #expect(insights.event(insights.events[1].id) == insights.events[1])
    #expect(insights.event("13:30") == nil)
}

@Test func olderHistoriesSayWhatTheyCannotKnow() throws {
    let lab = try Lab()
    let start = Lab.at(0, 14, 5)
    try lab.stretch(from: start, bytes: 6_000_000_000, timeline: false)
    // Version 0.1 kept timing and processes only inside rule hits.
    let frames = (0..<10).map { index -> NativeFrame in
        let from = start.addingTimeInterval(Double(index) * 30), to = from.addingTimeInterval(30)
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "200000000",
                           processes: [ProcessContribution(pid: 1, start: 1, name: "helper", application: "Safari", readBytes: 0,
                                                           writtenBytes: 200_000_000, residentBytes: 0, footprintBytes: 0)],
                           block: [BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                                 bytesWritten: 600_000_000, readOperations: 0, writeOperations: 1, sleepGap: false)],
                           elapsedSeconds: 30, sleepGap: false, swapOutPages: 0)
    }
    try lab.history.record(Anomaly(id: UUID(), machine: lab.history.machine, reason: "block-burst", thresholdBytesPerSecond: 1,
                                   preceding: Array(frames.dropLast()), triggering: frames[9]))
    let insights = try lab.insights(now: Lab.at(0, 15))
    let result = try insights.investigate(try #require(insights.events.last))
    #expect(!result.coverage.completeAttribution)
    #expect(result.contributors.map(\.name) == ["Safari"])
    #expect(result.contributors.first?.writtenBytes == 2_000_000_000)
    #expect(result.attributionConfidence == .low)
    #expect(try #require(result.unexplainedBytes) == 4_000_000_000)
    #expect(result.findings.contains { $0.topic == .gap })
    #expect(result.coverage.notes.contains { $0.contains("cannot be recovered") })
    #expect(result.timeline.count == 10)
    #expect(result.alerts.count == 1)
}

@Test func usualActivityNeedsFiveDaysAndIgnoresToday() throws {
    let lab = try Lab()
    try lab.quietDays(0...3)
    #expect(try lab.insights(now: Lab.at(3, 20)).overview().level == .learning)
    try lab.quietDays(4...5)
    try lab.stretch(from: Lab.at(6, 9), bytes: 250_000_000)
    var page = try lab.insights(now: Lab.at(6, 9, 30)).overview()
    #expect(page.level == .typical)
    #expect(page.usualDayBytes.map { abs(Double($0) - 1e9) < 1e7 } == true)
    try lab.stretch(from: Lab.at(6, 10), bytes: 9_000_000_000)
    page = try lab.insights(now: Lab.at(6, 10, 30)).overview()
    #expect(page.level == .veryHigh)
    #expect(page.events.count == 1)
    #expect(page.health.level == .good && page.health.percentageUsed == 2)
}

@Test func missingEvidenceIsNeverReportedAsIdle() throws {
    let lab = try Lab()
    #expect(throws: WritewakeError.self) { try lab.insights(now: Lab.at(0, 1)).investigate(from: Lab.at(0, 0), to: Lab.at(0, 1)) }
    try lab.stretch(from: Lab.at(0, 9), bytes: 100_000_000)
    // The Mac restarted, so nothing connects the two readings.
    try lab.history.append([lab.sample(Lab.at(1, 9), boot: "next")])
    let insights = try lab.insights(now: Lab.at(1, 10))
    #expect(throws: WritewakeError.self) { try insights.investigate(from: Lab.at(5, 0), to: Lab.at(5, 1)) }
    #expect(insights.days.contains { !$0.complete })
    let restart = try insights.investigate(from: Lab.at(0, 12), to: Lab.at(1, 9, 1))
    #expect(restart.findings.contains { $0.topic == .restart })
    #expect(insights.events.isEmpty)
}

@Test func localTimesAreReadTheWayPeopleTypeThem() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(0, 9), bytes: 100_000_000)
    let insights = try lab.insights(now: Lab.at(1, 10))
    #expect(insights.parse("09:30") == Lab.at(1, 9, 30))
    // Later than now means the previous day.
    #expect(insights.parse("23:00") == Lab.at(0, 23))
    #expect(insights.parse("yesterday") == Lab.at(0, 0))
    #expect(insights.parse("2027-01-14 08:15") == Date(timeIntervalSince1970: 1_799_914_500))
    #expect(insights.parse("25:99") == nil && insights.parse("soon") == nil)
}

@Test func monitorStatusFollowsAwakeTimeNotTheWallClock() throws {
    let saved = Date(timeIntervalSince1970: 1_800_000_000)
    var sample = StorageSample(machine: "m", device: "d", time: saved, source: "live", boot: "b", continuous: 1, awake: 1_000_000_000_000,
                               smart: SMART(counters: ["data_units_written": "1"], passed: true, exitStatus: 0, warnings: []))
    func state(_ awake: Double, boot: String = "b", watching: Bool = true, window: Date? = nil) -> MonitorStatus.State {
        MonitorStatus.evaluate(latest: sample, lastWindowEnd: window, watching: watching,
                               now: PilotClock(boot: boot, awake: awake, wall: saved.addingTimeInterval(86400))).state
    }
    // A day later on the wall, but only ten minutes awake.
    #expect(state(1600) == .running)
    #expect(state(4000) == .delayed)
    #expect(state(4000, window: saved.addingTimeInterval(2500)) == .running)
    #expect(state(1600, watching: false) == .stopped)
    #expect(state(60, boot: "next") == .starting)
    #expect(state(4000, boot: "next") == .delayed)
    #expect(MonitorStatus.evaluate(latest: nil, lastWindowEnd: nil, watching: false).state == .never)
    sample.smart = nil
    sample.issue = "smartctl unavailable"
    let broken = MonitorStatus.evaluate(latest: sample, lastWindowEnd: nil, watching: true, now: PilotClock(boot: "b", awake: 1600, wall: saved))
    #expect(!broken.isHealthy && broken.problem == "smartctl unavailable")
}

@Test func watchingIsDetectedWithoutTakingTheLock() throws {
    let lab = try Lab()
    #expect(!MonitorStatus.isWatching(lab.directory))
    var lock: StateLock? = try StateLock(directory: lab.directory, name: "watch.lock")
    #expect(MonitorStatus.isWatching(lab.directory))
    withExtendedLifetime(lock) {}
    lock = nil
    #expect(!MonitorStatus.isWatching(lab.directory))
    _ = try StateLock(directory: lab.directory, name: "watch.lock")
}

@Test func failingDriveIsTheFirstThingSaid() throws {
    let lab = try Lab()
    try lab.history.append([lab.sample(Lab.at(0, 9)), lab.sample(Lab.at(0, 9, 5), counters: ["media_errors": "3"], passed: false)])
    let health = try lab.insights(now: Lab.at(0, 10)).health()
    #expect(health.level == .attention)
    #expect(health.reasons.count == 2)
}

@Test func recentWritesAppearBeforeTheNextCounterReading() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(0, 9), bytes: 100_000_000)
    let start = Lab.at(0, 9, 5)
    let frames = (0..<4).map { index -> NativeFrame in
        let from = start.addingTimeInterval(Double(index) * 30), to = from.addingTimeInterval(30)
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0", processes: [],
                           block: [BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                                 bytesWritten: 50_000_000, readOperations: 0, writeOperations: 1, sleepGap: false)],
                           elapsedSeconds: 30, sleepGap: false, awakeSeconds: 30)
    }
    try lab.history.append([], nativeWindow: NativeWindow(frames, cadence: 30))
    #expect(try lab.insights(now: Lab.at(0, 9, 10)).overview().last24HoursBytes == 299_840_000)
}

@Test func wordingIsShortAndConsistent() {
    #expect(Readable.bytes(999) == "999 B")
    #expect(Readable.bytes(16_183_000_000) == "16.2 GB")
    #expect(Readable.bytes(999_600_000) == "1.00 GB")
    #expect(Readable.bytes(62_710_000_000_000) == "62.7 TB")
    #expect(Readable.duration(30) == "30 seconds")
    #expect(Readable.duration(300) == "5 minutes")
    #expect(Readable.duration(7200) == "2 hours")
    #expect(Readable.percent(0.004) == "<1%")
    #expect(SourceLabel.of("mds_stores", kind: .system).title == "Spotlight")
    #expect(SourceLabel.of("Safari", kind: .app).category == .browser)
}

@Test func summaryNamesTheRealLeaderAndBlocksKeepTotals() throws {
    let lab = try Lab()
    for index in 0..<3 {
        try lab.stretch(from: Lab.at(0, 9, index * 5), bytes: 4_000_000_000, swap: 1_600_000_000,
                        sources: [lab.browser(900_000_000)])
    }
    let insights = try lab.insights(now: Lab.at(0, 10))
    let result = try insights.investigate(from: Lab.at(0, 8), to: Lab.at(0, 10))
    // Swapping wrote more than the app, so it must be named first.
    let swapping = try #require(result.summary.range(of: "emory swapping")), app = try #require(result.summary.range(of: "Safari"))
    #expect(swapping.lowerBound < app.lowerBound)
    let blocks = result.blocks(of: 900, calendar: insights.readable.calendar)
    #expect(blocks.count == 1 && blocks[0].start == Lab.at(0, 9))
    #expect(blocks.reduce(0) { $0 + $1.writtenBytes } == result.timeline.reduce(0) { $0 + $1.writtenBytes })
    #expect(blocks.reduce(0) { $0 + $1.swapBytes } == result.timeline.reduce(0) { $0 + $1.swapBytes })
}

@Test func coarseTotalsNameThePeriodTheyCover() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(3, 12), bytes: 900_000_000, sources: [], timeline: false)
    let insights = try lab.insights(now: Lab.at(3, 13))
    let narrow = try insights.investigate(from: Lab.at(3, 12, 1), to: Lab.at(3, 12, 2))
    #expect(narrow.start == Lab.at(3, 12) && narrow.end == Lab.at(3, 12, 5))
    #expect(narrow.writtenBytes == 899_584_000)
    #expect(narrow.coverage.notes.contains { $0.contains("more than you asked for") })
    // A few minutes at the edge of a long period are not worth a warning.
    let day = try insights.investigate(from: Lab.at(3, 12, 2), to: Lab.at(3, 13))
    #expect(!day.coverage.notes.contains { $0.contains("more than you asked for") })
}

@Test func rollingDayDoesNotExcludeAGapItAlreadyCounted() throws {
    for hour in [16, 25] {
        let lab = try Lab()
        try lab.stretch(from: Lab.at(1, 14), bytes: 102_400_000)
        try lab.stretch(from: Lab.at(1, hour), bytes: 102_400_000, missed: 1_024_000_000)
        let page = try lab.insights(now: Lab.at(2, 10)).overview()
        #expect(page.last24HoursBytes == 1_228_800_000)
        #expect(page.undatedNote == nil)
        #expect(page.todayBytes == (hour == 16 ? 0 : 102_400_000))
    }
}

@Test func disjointDrivesKeepTheirIntervalsWithoutDoublingSwap() throws {
    let lab = try Lab()
    func row(_ minute: Int, _ drive: String, units: Int) -> StorageSample {
        var sample = lab.sample(Lab.at(1, 9, minute), counters: ["data_units_written": String(units)])
        sample.device = drive
        sample.system?.vm["swapouts"] = UInt64(minute)
        return sample
    }
    let first = [row(0, "A", units: 0), row(5, "A", units: 100)]
    let next = row(5, "B", units: 0)
    #expect(ActivityBuilder.slices(first + [row(6, "B", units: 0)], windows: []).map(\.bytes) == [51_200_000])
    let both = ActivityBuilder.slices(first + [next, row(10, "B", units: 200)], windows: [])
    #expect(both.map(\.bytes) == [51_200_000, 102_400_000])
    let together = ActivityBuilder.slices(first + [row(0, "B", units: 0), row(5, "B", units: 200)], windows: [])
    #expect(together.map(\.bytes) == [153_600_000])
    #expect(together.first?.swap == 5 * 16_384)
}

@Test func aDriveReturningFromAGapDoesNotInventABurstOnAnotherDrive() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 8, 15), bytes: 10_000_000_000)
    let windows = try lab.history.windows(since: Lab.at(1, 8))
    #expect(!windows.isEmpty)
    func row(_ second: Int, _ drive: String, units: Int = 0) -> StorageSample {
        var sample = lab.sample(Lab.at(1, 8).addingTimeInterval(Double(second)), counters: ["data_units_written": String(units)])
        sample.device = drive
        sample.system?.vm["swapouts"] = UInt64(second)
        return sample
    }
    // Drives sampled one second apart still yield two distinct polling intervals.
    let staggered = [row(0, "A"), row(1, "B"), row(300, "A", units: 1), row(301, "B", units: 2),
                     row(600, "A", units: 4), row(601, "B", units: 6)]
    let polls = ActivityBuilder.slices(staggered, windows: [])
    #expect(polls.map(\.bytes) == [3 * 512_000, 7 * 512_000])
    #expect(polls.reduce(0) { $0 + ($1.swap ?? 0) } == 601 * 16_384)

    for overlap in [1, 3601] {
        let samples = [row(0, "A"), row(7200 - overlap, "B"), row(7200, "A", units: 117_188), row(7500, "B")]
        let slices = ActivityBuilder.slices(samples, windows: windows)
        #expect(slices.first?.start == Lab.at(1, 8))
        #expect(slices.first?.unmonitored == true)
        #expect(slices.reduce(0) { $0 + $1.bytes } == 117_188 * 512_000)
        #expect(slices.reduce(0) { $0 + ($1.swap ?? 0) } == 7500 * 16_384)
        #expect(slices.reduce(0) { $0 + ($1.awake ?? 0) } == 7500)
        #expect(ActivityBuilder.runs(slices).isEmpty)
    }
}

@Test func overviewRoundTripKeepsWritersBeyondTheDisplayLimit() throws {
    let lab = try Lab()
    for batch in 0..<3 {
        let writers = (1...5).map { ActivitySource(name: "Editor \(batch * 5 + $0)", kind: .app, writtenBytes: 1_024_000) }
        try lab.stretch(from: Lab.at(1, 9, batch * 5), bytes: 5_120_000, sources: writers)
    }
    let overview = try lab.insights(now: Lab.at(1, 10)).overview()
    #expect(overview.apps.count == 12)
    #expect(overview.allWriterBytes == 15_360_000)
    let encoded = try JSONEncoder().encode(overview)
    let decoded = try JSONDecoder().decode(Overview.self, from: encoded)
    #expect(decoded.allWriterBytes == overview.allWriterBytes)

    var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    legacy.removeValue(forKey: "hiddenWriterBytes")
    let old = try JSONDecoder().decode(Overview.self, from: JSONSerialization.data(withJSONObject: legacy))
    #expect(old.allWriterBytes == 12_288_000)
}

@Test(arguments: [0, 20_000])
func measuredBurstSurvivesAnotherDrivesOvernightGap(gapUnits: Int) throws {
    let lab = try Lab()
    func row(_ minute: Int, _ drive: String, units: Int) -> StorageSample {
        var sample = lab.sample(Lab.at(1, 0, minute), counters: ["data_units_written": String(units)])
        sample.device = drive
        sample.system?.vm["swapouts"] = UInt64(60 + minute)
        return sample
    }
    var samples = [row(-60, "A", units: 0), row(25, "B", units: 0)]
    for minute in stride(from: 30, through: 65, by: 5) {
        if minute == 60 { samples.append(row(minute, "A", units: gapUnits)) }
        samples.append(row(minute, "B", units: 6_000))
    }
    try lab.history.append(samples)
    let insights = try lab.insights(now: Lab.at(1, 1, 6))
    let page = insights.overview()
    #expect(page.todayBytes == 3_072_000_000)
    #expect(page.last24HoursBytes == UInt64(6_000 + gapUnits) * 512_000)
    #expect(page.swapBytes == 125 * 16_384)
    #expect(insights.slices.reduce(0) { $0 + ($1.awake ?? 0) } == 125 * 60)
    #expect(insights.days.last?.writtenBytes == 3_072_000_000)
    #expect(insights.events.map(\.writtenBytes) == [3_072_000_000])
    #expect(insights.events.first?.start == Lab.at(1, 0, 25))
    #expect(insights.events.first?.end == Lab.at(1, 0, 30))
}

@Test func staggeredDrivesKeepDistinctPolls() throws {
    let lab = try Lab()
    var samples: [StorageSample] = []
    for poll in [0, 300, 600] {
        for offset in [0, 6, 12] {
            let second = poll + offset
            var row = lab.sample(Lab.at(1, 9).addingTimeInterval(Double(second)),
                                 counters: ["data_units_written": poll == 0 ? "0" : "2000"])
            row.device = "ssd-\(offset)"
            row.system?.vm["swapouts"] = UInt64(second)
            samples.append(row)
        }
    }
    let slices = ActivityBuilder.slices(samples, windows: [])
    #expect(slices.map(\.bytes) == [3_072_000_000, 0])
    #expect(slices.reduce(0) { $0 + ($1.awake ?? 0) } == 612)
    #expect(slices.reduce(0) { $0 + ($1.swap ?? 0) } == 612 * 16_384)
    #expect(ActivityBuilder.runs(slices).first?.count == 1)
}

@Test func aGapStartingDuringABurstKeepsItsOwnBytesAndEndTime() throws {
    let lab = try Lab()
    func row(_ minute: Int, _ drive: String, units: Int) -> StorageSample {
        var sample = lab.sample(Lab.at(1, 9, minute), counters: ["data_units_written": String(units)])
        sample.device = drive
        return sample
    }
    try lab.history.append([row(0, "A", units: 0), row(2, "B", units: 0), row(5, "A", units: 6_000),
                            row(10, "A", units: 12_000), row(65, "B", units: 20_000)])
    let insights = try lab.insights(now: Lab.at(1, 10, 6))
    #expect(insights.recordedUntil == Lab.at(1, 10, 5))
    #expect(insights.days.last?.writtenBytes == 32_000 * 512_000)
    #expect(insights.days.last?.complete == false)
    #expect(insights.events.map(\.writtenBytes) == [12_000 * 512_000])
    #expect(insights.events.first?.awakeSeconds == 600)
}

@Test func unequalDriveSpansKeepTheLongerMeasurement() throws {
    let lab = try Lab()
    func row(_ second: Int, _ drive: String, units: Int = 0) -> StorageSample {
        var sample = lab.sample(Lab.at(1, 9).addingTimeInterval(Double(second)), counters: ["data_units_written": String(units)])
        sample.device = drive
        return sample
    }
    // The slow drive's counter covers most of the first poll as well as the second.
    for offset in [0, 1] {
        let samples = [row(0, "A"), row(offset, "B"), row(300, "A"), row(600 + offset, "B", units: 6_000)]
        let slices = ActivityBuilder.slices(samples, windows: [])
        #expect(slices.map(\.bytes) == [3_072_000_000])
        #expect(slices.first?.awake == Double(600 + offset))
        #expect(ActivityBuilder.runs(slices).isEmpty)
    }
}
