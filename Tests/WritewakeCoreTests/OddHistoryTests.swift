import Foundation
import Testing
@testable import WritewakeCore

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

    // The next reading has no app detail, so the period falls back to whole readings.
    try lab.stretch(from: Lab.at(1, 9, 5), bytes: 400_000_000, timeline: false)
    let mixed = try lab.insights(now: Lab.at(1, 9, 12)).investigate(from: start.addingTimeInterval(90), to: Lab.at(1, 9, 12))
    #expect(mixed.writtenBytes! > 990_000_000)
    #expect(mixed.contributors[0].writtenBytes == 600_000_000)
    #expect(mixed.unexplainedBytes! > 390_000_000 && mixed.unexplainedBytes! < 410_000_000)
}
