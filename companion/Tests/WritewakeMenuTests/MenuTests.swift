import AppKit
import Foundation
import Testing
@testable import WritewakeCore
@testable import WritewakeMenu

private let zone = TimeZone(identifier: "Asia/Kolkata")!
private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar
}
/// Midnight in India, which is half past the hour in UTC.
private let midnight = Date(timeIntervalSince1970: 1_800_037_800)

private func directory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return url
}

private func event(_ id: String, end: Date, ongoing: Bool = false) -> ActivityEvent {
    ActivityEvent(id: id, start: end.addingTimeInterval(-600), end: end, awakeSeconds: 600, writtenBytes: 9_000_000_000,
                  swapBytes: 0, peakBytesPerHour: nil, afterWake: false, ongoing: ongoing,
                  topSources: ["Example Browser", "Example Sync"], alerts: 0)
}

private func page(events: [ActivityEvent], state: MonitorStatus.State = .running, health: SSDHealth.Level = .good, now: Date) -> Page {
    let monitor = MonitorStatus(state: state, lastSaved: now, awakeSecondsSinceSave: 0, problem: nil)
    let condition = SSDHealth(level: health, headline: "", reasons: health == .good ? [] : ["The SSD reports a warning."], model: nil,
                              checked: now, lifetimeWrittenBytes: nil, percentageUsed: nil, temperature: nil, averageDailyBytes: nil, yearsToRepeatLifetime: nil)
    let overview = Overview(asOf: now, monitor: monitor, health: condition, last24HoursBytes: nil, todayBytes: nil, usualByNowBytes: nil,
                            usualDayBytes: nil, level: .typical, verdict: "", days: [], apps: [], explainedShare: nil, includesOtherDisks: false,
                            undatedBytes: nil, undatedSince: nil, swapBytes: 0, events: events)
    return Page(overview: overview, days: [], events: events, apps: [], since: nil)
}

@MainActor @Test func notificationsAnnounceEachThingOnce() {
    let now = midnight.addingTimeInterval(50_000)
    let old = event("1", end: now.addingTimeInterval(-5000)), fresh = event("2", end: now.addingTimeInterval(-300))
    // Turning notices on does not replay the past.
    let first = Notifier.pending(page(events: [old], now: now), lastEvent: nil, lastProblem: nil)
    #expect(first.messages.isEmpty && first.event == "1")
    let second = Notifier.pending(page(events: [fresh, old], now: now), lastEvent: "1", lastProblem: nil)
    #expect(second.messages.map(\.id) == ["2"] && second.messages[0].body.contains("Example Browser and Example Sync"))
    #expect(Notifier.pending(page(events: [fresh, old], now: now), lastEvent: second.event, lastProblem: nil).messages.isEmpty)
    // A period still under way waits until it ends.
    #expect(Notifier.pending(page(events: [event("3", end: now, ongoing: true), fresh], now: now), lastEvent: "2", lastProblem: nil).messages.isEmpty)
    // Yesterday's burst, first seen after a long absence, is not worth an interruption.
    #expect(Notifier.pending(page(events: [old], now: now), lastEvent: "0", lastProblem: nil).messages.isEmpty)
}

@MainActor @Test func notificationsReportProblemsOnce() {
    let now = midnight
    let stopped = Notifier.pending(page(events: [], state: .stopped, now: now), lastEvent: "none", lastProblem: nil)
    #expect(stopped.messages.map(\.title) == ["Monitoring is off"] && stopped.problem == "monitor")
    #expect(Notifier.pending(page(events: [], state: .stopped, now: now), lastEvent: "none", lastProblem: "monitor").messages.isEmpty)
    let failing = Notifier.pending(page(events: [], state: .stopped, health: .attention, now: now), lastEvent: "none", lastProblem: "monitor")
    #expect(failing.messages.map(\.id) == ["health"])
    #expect(Notifier.pending(page(events: [], now: now), lastEvent: "none", lastProblem: "health").problem == nil)
}

@Test func chartsKeepEmptyDaysInPlace() {
    let known = [DayBytes(day: midnight, bytes: 5), DayBytes(day: midnight.addingTimeInterval(-3 * 86400), bytes: 7)]
    let days = DayBytes.recent(known, count: 5, until: midnight.addingTimeInterval(4000), calendar: calendar)
    #expect(days.map(\.bytes) == [0, 7, 0, 0, 5])
    #expect(DayBytes.span(known, until: midnight, calendar: calendar).count == 7)
    #expect(DayBytes.span([DayBytes(day: midnight.addingTimeInterval(-90 * 86400), bytes: 1)], until: midnight, calendar: calendar).count == 30)
}

@MainActor @Test func timelineTicksFallOnLocalClockTimes() {
    let ticks = TimelineChart.ticks(from: midnight.addingTimeInterval(9 * 3600 + 23 * 60), to: midnight.addingTimeInterval(10 * 3600 + 12 * 60), calendar: calendar)
    #expect(!ticks.isEmpty && ticks.count <= 6)
    #expect(ticks.allSatisfy { calendar.component(.minute, from: $0) % 5 == 0 && calendar.component(.second, from: $0) == 0 })
    #expect(TimelineChart.ticks(from: midnight, to: midnight, calendar: calendar).isEmpty)
}

@MainActor @Test func menuBarNumbersStayShort() {
    #expect(AppDelegate.compact(812_400_000) == "812 MB")
    #expect(AppDelegate.compact(4_530_000_000) == "4.5 GB")
    #expect(AppDelegate.compact(49_100_000_000) == "49 GB")
    #expect(StatusIcon.image(attention: true, dimmed: false).isTemplate)
}

@MainActor @Test func storeReportsAMissingAndADamagedHistoryWithoutChangingThem() async throws {
    let folder = try directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(directory: folder)
    func settle() async { while store.refreshed == nil { try? await Task.sleep(for: .milliseconds(5)) } }
    store.refresh()
    await settle()
    guard case .empty = store.phase else { Issue.record("Expected an empty state"); return }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

    let file = folder.appendingPathComponent("history.sqlite3"), bytes = Data(repeating: 65, count: 8192)
    #expect(FileManager.default.createFile(atPath: file.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
    let damaged = Store(directory: folder)
    damaged.refresh()
    while damaged.refreshed == nil { try await Task.sleep(for: .milliseconds(5)) }
    guard case .failed = damaged.phase else { Issue.record("Expected a failure"); return }
    #expect(try Data(contentsOf: file) == bytes)
}

@Test func serviceControlNeedsHomebrewAndWritewake() throws {
    let prefix = try directory()
    defer { try? FileManager.default.removeItem(at: prefix) }
    #expect(ServiceControl.detect(prefixes: [prefix.path]).brew == nil)
    for path in ["bin", "opt/writewake/bin"] {
        try FileManager.default.createDirectory(at: prefix.appendingPathComponent(path), withIntermediateDirectories: true)
    }
    FileManager.default.createFile(atPath: prefix.path + "/bin/brew", contents: nil, attributes: [.posixPermissions: 0o700])
    #expect(ServiceControl.detect(prefixes: [prefix.path]).brew == nil)
    FileManager.default.createFile(atPath: prefix.path + "/opt/writewake/bin/writewake", contents: nil, attributes: [.posixPermissions: 0o700])
    #expect(ServiceControl.detect(prefixes: [prefix.path]).brew == prefix.path + "/bin/brew")
}

/// The key words lean only when the sentence has them, and the words themselves never change.
@Test func headlinesKeepTheirWords() {
    let styled = Headline.styled("Much higher than usual today", emphasis: "Much higher", size: 20)
    #expect(String(styled.characters) == "Much higher than usual today")
    #expect(styled.runs.count == 2)
    #expect(Headline.styled("Learning what is normal", emphasis: "higher", size: 20).runs.count == 1)
    #expect(Headline.styled("No writes yet", emphasis: nil, size: 20).runs.count == 1)
}
