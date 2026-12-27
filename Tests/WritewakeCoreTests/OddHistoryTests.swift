import Foundation
import Testing
@testable import WritewakeCore

@Test func anIdleSSDHasNoUnmatchedPercentage() {
    #expect(Investigation.unmatchedShare(missing: 0, total: 0) == nil)
    #expect(Investigation.unmatchedShare(missing: 1, total: 100) == nil)
    #expect(Investigation.unmatchedShare(missing: 2, total: 100) == 0.02)
}

/// Histories with clock changes, missing days, old summaries and other disks.
@Test func batchThatEndsBeforeItStartsIsIgnored() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 600_000_000, sources: [lab.browser(600_000_000)])
    let back = NativeFrame(time: Lab.at(1, 8), intervalStart: Lab.at(1, 9), coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                           processes: [], block: [], elapsedSeconds: 30, sleepGap: false, awakeSeconds: 30, sources: [lab.browser(5)],
                           attributedWriteBytes: 5)
    let first = NativeFrame(time: Lab.at(1, 9, 10), intervalStart: Lab.at(1, 9, 9), coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                            processes: [], block: [], elapsedSeconds: 30, sleepGap: false, awakeSeconds: 30, sources: [lab.browser(5)],
                            attributedWriteBytes: 5)
    try lab.history.append([lab.sample(Lab.at(1, 9, 6))], nativeWindow: NativeWindow([first, back], cadence: 30))
    let insights = try lab.insights(now: Lab.at(1, 9, 11))
    #expect(insights.overview().todayBytes == 599_552_000)
    #expect(insights.apps(from: Lab.at(1, 0)).first?.name == "Safari")
    _ = try insights.investigate(from: Lab.at(1, 7), to: Lab.at(1, 10))
}

@Test func writesFromUnmonitoredDaysBelongToNoDay() throws {
    let lab = try Lab()
    try lab.quietDays(0...5)
    // Off from day 5 at noon until day 8 at 13:50, awake for some of it.
    try lab.stretch(from: Lab.at(8, 13, 50), bytes: 1_000_000_000, sources: [lab.browser(1_000_000_000)], missed: 60_000_000_000)
    let insights = try lab.insights(now: Lab.at(8, 14))
    let page = insights.overview()
    #expect(page.todayBytes! < 1_100_000_000 && page.last24HoursBytes! < 1_100_000_000)
    #expect(page.undatedBytes! > 59_000_000_000 && page.undatedNote != nil)
    #expect(![.high, .veryHigh].contains(page.level))
    #expect(page.days.allSatisfy { $0.writtenBytes < 2_000_000_000 })
    let today = try insights.investigate(from: Lab.at(8, 0), to: Lab.at(8, 14))
    #expect(today.writtenBytes! < 1_100_000_000)
    #expect(today.coverage.notes.contains { $0.contains("while monitoring was off") })
    #expect(!today.findings.contains { $0.topic == .wake })

    let gap = try insights.investigate(from: Lab.at(6, 8), to: Lab.at(6, 9))
    #expect(gap.writtenBytes == nil && gap.timeline.isEmpty)
    #expect(gap.coverage.measuredShare == 0)
    #expect(gap.coverage.notes.contains { $0.contains("not counted") })
}

@Test func hourlySummariesAreMonitoredTimeAndLimitClaims() throws {
    let lab = try Lab()
    // An hour of 24 GB, saved the way pruning keeps it: one reading with a planned hour before it.
    try lab.stretch(from: Lab.at(0, 10), bytes: 1_000_000_000)
    try lab.hour(endingAt: Lab.at(0, 11, 5), bytes: 24_000_000_000)
    try lab.quietDays(1...6)
    try lab.stretch(from: Lab.at(7, 12), bytes: 6_000_000_000, sources: [lab.browser(6_000_000_000)])
    let insights = try lab.insights(now: Lab.at(7, 13))
    #expect(insights.slices[1].bytes > 23_000_000_000 && !insights.slices[1].unmonitored)
    #expect(insights.events.count == 2 && insights.events[0].writtenBytes > 23_000_000_000)
    let result = try insights.investigate(try #require(insights.events.last))
    #expect(result.findings.contains { $0.topic == .pattern && $0.text.contains("happened once") })
    #expect(!result.headline.contains("largest on record"))
    #expect(insights.detailedSince == Lab.at(0, 11, 5))
}

@Test func writesToOtherDisksAreNotSSDWrites() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 1_000_000_000,
                    sources: [ActivitySource(name: "Finder", kind: .app, bundle: "example.finder", writtenBytes: 100_000_000_000)])
    let insights = try lab.insights(now: Lab.at(1, 9, 10))
    let result = try insights.investigate(from: Lab.at(1, 9), to: Lab.at(1, 9, 5))
    #expect(result.explainedBytes == nil && result.contributors[0].share == nil && result.attributionConfidence == .low)
    #expect(result.coverage.notes.contains { $0.contains("every disk") })
    #expect(!result.findings.contains { $0.text.contains("%") && $0.topic == .contributors })
    #expect(insights.overview().includesOtherDisks && insights.overview().explainedShare == nil)
}

@Test func partialAppDetailIsNotCalledComplete() throws {
    let lab = try Lab()
    for index in 0..<24 { try lab.stretch(from: Lab.at(1, 9, index * 5), bytes: 500_000_000, timeline: false) }
    try lab.stretch(from: Lab.at(1, 11), bytes: 50_000_000, sources: [lab.browser(50_000_000)])
    let result = try lab.insights(now: Lab.at(1, 11, 10)).investigate(from: Lab.at(1, 9), to: Lab.at(1, 11, 5))
    #expect(!result.coverage.completeAttribution && result.coverage.resolutionSeconds == 300)
    #expect(result.coverage.notes.contains { $0.contains("only saved for part") })
}

@Test func readingWithAnOldDateHidesNothingElse() throws {
    let lab = try Lab()
    try lab.quietDays(0...8)
    try lab.history.append([lab.sample(Date(timeIntervalSince1970: 1_700_000_000), ticksAt: Lab.at(9, 8))])
    try lab.stretch(from: Lab.at(9, 9), bytes: 1_000_000, sources: [lab.browser(1_000_000)])
    let insights = try lab.insights(now: Lab.at(9, 10))
    #expect(insights.days.filter { $0.writtenBytes > 900_000_000 }.count == 9)
    #expect(insights.overview().level != .learning)
}

@Test func usualFileSystemWorkExcludesSwap() throws {
    let lab = try Lab()
    for day in 0...6 {
        try lab.stretch(from: Lab.at(day, 9), bytes: 1_100_000_000, swap: 1_000_013_824,
                        sources: [ActivitySource(name: "macOS kernel", kind: .kernel, writtenBytes: 1_100_000_000)])
    }
    let app = try #require(try lab.insights(now: Lab.at(6, 10)).apps(from: Lab.at(6, 0)).first { $0.kind == .kernel })
    #expect(app.typicalDayBytes! < 110_000_000 && app.writtenBytes < 110_000_000)
}

@Test func smallSwapIsNotAMemoryShortage() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 2_560_000, swap: 983_040, sources: [lab.browser(1_000_000)])
    let result = try lab.insights(now: Lab.at(1, 9, 10)).investigate(from: Lab.at(1, 9), to: Lab.at(1, 9, 5))
    #expect(!result.findings.contains { $0.text.contains("short of memory") })
}

/// `--last` rarely starts where a reading does. Apps and the total must still cover the same minutes.
@Test func periodStartingInsideAReadingComparesTheSameMinutes() throws {
    let lab = try Lab()
    let start = Lab.at(1, 9)
    try lab.stretch(from: start, bytes: 600_000_000, sources: [lab.browser(600_000_000)])
    let part = try lab.insights(now: Lab.at(1, 9, 8)).investigate(from: start.addingTimeInterval(90), to: Lab.at(1, 9, 8))
    #expect(part.writtenBytes! < 430_000_000 && part.writtenBytes! > 410_000_000)
    #expect(part.unexplainedBytes! < 5_000_000 && part.contributors[0].share! > 0.98)
    #expect(part.timeline.first?.start == part.start)
    #expect(part.timeline.reduce(0) { $0 + $1.writtenBytes } == part.writtenBytes)
    #expect(try #require(part.peakTime) >= part.start)

    // The next reading has no app detail, so the period falls back to whole readings.
    try lab.stretch(from: Lab.at(1, 9, 5), bytes: 400_000_000, timeline: false)
    let mixed = try lab.insights(now: Lab.at(1, 9, 12)).investigate(from: start.addingTimeInterval(90), to: Lab.at(1, 9, 12))
    #expect(mixed.writtenBytes! > 990_000_000)
    #expect(mixed.contributors[0].writtenBytes == 600_000_000)
    #expect(mixed.unexplainedBytes! > 390_000_000 && mixed.unexplainedBytes! < 410_000_000)
    #expect(mixed.timeline.count == 11)
    #expect(mixed.timeline.prefix(10).allSatisfy { $0.sources.first?.name == "Safari" && $0.awakeSeconds == 30 })
    #expect(mixed.timeline.prefix(10).allSatisfy { !$0.exceedsSSD && $0.sources.first?.writtenBytes == $0.writtenBytes })
    #expect(mixed.timeline.reduce(0) { $0 + $1.writtenBytes } == mixed.writtenBytes)
}

@Test func smallDriverReadingCannotManufactureASpike() throws {
    let lab = try Lab()
    let start = Lab.at(1, 9), end = Lab.at(1, 9, 10)
    try lab.stretch(from: start, bytes: 512_000, timeline: false)
    try lab.stretch(from: Lab.at(1, 9, 5), bytes: 0, timeline: false)
    let frames = (0..<10).map { index -> NativeFrame in
        let from = start.addingTimeInterval(Double(index * 30)), to = from.addingTimeInterval(30)
        let block = BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                  bytesWritten: index == 0 ? 1_000 : 0, readOperations: 0, writeOperations: 1, sleepGap: false)
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                           processes: [], block: [block], elapsedSeconds: 30, awakeSeconds: 30)
    }
    try lab.history.append([], nativeWindow: NativeWindow(frames, cadence: 30))
    let result = try lab.insights(now: end).investigate(from: start, to: end)
    #expect(result.timeline.map(\.writtenBytes) == [512_000, 0])
    #expect(result.peakBytesPerHour == 6_144_000)
}

@Test func twoDetailedReadingsKeepPartialTiming() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 600_000_000)
    try lab.stretch(from: Lab.at(1, 9, 5), bytes: 400_000_000)
    let from = Lab.at(1, 9).addingTimeInterval(90), to = Lab.at(1, 9, 10)
    let result = try lab.insights(now: to).investigate(from: from, to: to)
    #expect(result.timeline.count == 17 && result.timeline.first?.start == from)
    #expect(result.timeline.reduce(0) { $0 + $1.writtenBytes } == 820_000_000)
}

@Test(arguments: [true, false])
func attributionNeedsCoalitionReadingsEvenWhenTheSSDIsCovered(intermittent: Bool) throws {
    let lab = try Lab()
    let start = Lab.at(1, 9)
    try lab.stretch(from: start, bytes: 200_000_000, timeline: false)
    let frames = (0..<10).map { i -> NativeFrame in
        let from = start.addingTimeInterval(Double(i * 30)), to = from.addingTimeInterval(30)
        let block = BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                  bytesWritten: 20_000_000, readOperations: 0, writeOperations: 1, sleepGap: false)
        let available = intermittent && i > 0
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                           processes: [], block: [block], elapsedSeconds: 30, sleepGap: false, awakeSeconds: 30,
                           sources: available ? [] : nil, attributedWriteBytes: available ? 0 : nil)
    }
    try lab.history.append([], nativeWindow: NativeWindow(frames, cadence: 30))
    let end = Lab.at(1, 9, 5), first = start.addingTimeInterval(30)
    let insights = try lab.insights(now: end)
    let missing = try insights.investigate(from: start, to: first)
    #expect(!missing.coverage.completeAttribution && missing.writtenBytes == 20_000_000)
    let mixed = try insights.investigate(from: start, to: end)
    #expect(!mixed.coverage.completeAttribution)
    let measuredZero = try insights.investigate(from: first, to: end)
    #expect(measuredZero.coverage.completeAttribution == intermittent)
}

@Test func appWritesWithAnIdleSSDHaveNoPercentage() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 0, sources: [lab.browser(1_000_000)])
    let result = try lab.insights(now: Lab.at(1, 10)).investigate(from: Lab.at(1, 9), to: Lab.at(1, 9, 5))
    #expect(result.writtenBytes == 0 && result.contributors.first?.writtenBytes == 1_000_000)
    #expect(!result.findings.contains { $0.topic == .contributors && $0.text.contains("%") })
}

@Test func kernelAloneCannotNameAnAppOnOtherDisks() throws {
    let lab = try Lab()
    let kernel = ActivitySource(name: "macOS kernel", kind: .kernel, writtenBytes: 2_000_000_000)
    try lab.stretch(from: Lab.at(1, 9), bytes: 1_000_000_000, sources: [kernel])
    let result = try lab.insights(now: Lab.at(1, 10)).investigate(from: Lab.at(1, 9), to: Lab.at(1, 9, 5))
    #expect(result.summary.contains("other disks") && !result.summary.contains("wrote the most"))
}

@Test func invalidBlockLengthsYieldNoBlocks() throws {
    let lab = try Lab()
    try lab.stretch(from: Lab.at(1, 9), bytes: 1_000_000_000)
    let result = try lab.insights(now: Lab.at(1, 10)).investigate(from: Lab.at(1, 9), to: Lab.at(1, 9, 5))
    try #require(!result.timeline.isEmpty)
    try #require(result.blocks(of: -1).isEmpty)
    for length in [0, Double.infinity, .nan, .leastNonzeroMagnitude] {
        #expect(result.blocks(of: length).isEmpty)
    }
}

@Test func aGapCannotBorrowAnotherDrivesTimeline() throws {
    let lab = try Lab()
    let start = Lab.at(1, 9), end = Lab.at(1, 9, 20)
    func gap(_ time: Date, units: String) -> StorageSample {
        var row = lab.sample(time, counters: ["data_units_written": units])
        row.device = "other"
        return row
    }
    try lab.history.append([gap(start, units: "0")])
    // Equal byte totals cannot establish that both drives wrote at the same times.
    for minute in [0, 5, 10] {
        try lab.stretch(from: Lab.at(1, 9, minute).addingTimeInterval(30), bytes: 3_072_000_000, sources: [lab.browser(3_072_000_000)])
    }
    try lab.history.append([gap(end, units: "18000")])
    let now = Lab.at(1, 9, 30)
    let insights = try lab.insights(now: now)
    let event = try #require(insights.events.first)
    #expect(try insights.investigate(event).writtenBytes == 9_216_000_000)
    let result = try insights.investigate(from: start, to: now)
    #expect(result.end == end)
    #expect(result.coverage.measuredShare == 2.0 / 3.0)
    #expect(result.timeline.filter { $0.sources.first?.name == "Safari" }.count == 30)
    #expect(result.timeline.first?.writtenBytes == 9_216_000_000)
    #expect(result.timeline.reduce(0) { $0 + $1.writtenBytes } == 18_432_000_000)
    #expect(result.peakBytesPerHour?.rounded() == 36_864_000_000)

    // Grouping a longer chart must not add the gap to the first half-minute's peak.
    for minute in stride(from: 20, through: 65, by: 5) {
        try lab.stretch(from: Lab.at(1, 9, minute), bytes: 512_000_000)
    }
    let later = Lab.at(1, 10, 10)
    let long = try lab.insights(now: later).investigate(from: start, to: later)
    #expect(long.peakBytesPerHour?.rounded() == 36_864_000_000)
}
