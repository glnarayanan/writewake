import AppKit
import Foundation
import SwiftUI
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

private func page(events: [ActivityEvent], state: MonitorStatus.State = .running, health: SSDHealth.Level = .good, now: Date,
                  today: UInt64? = nil, swap: UInt64 = 0, total: UInt64? = nil, apps: [AppUsage] = []) -> Page {
    let monitor = MonitorStatus(state: state, lastSaved: now, awakeSecondsSinceSave: 0, problem: nil)
    let condition = SSDHealth(level: health, headline: "", reasons: health == .good ? [] : ["The SSD reports a warning."], model: nil,
                              checked: now, lifetimeWrittenBytes: nil, percentageUsed: nil, temperature: nil, averageDailyBytes: nil, yearsToRepeatLifetime: nil)
    let overview = Overview(asOf: now, monitor: monitor, health: condition, last24HoursBytes: total, todayBytes: today, usualByNowBytes: nil,
                            usualDayBytes: nil, level: .typical, verdict: "", days: [], apps: apps, explainedShare: nil, includesOtherDisks: false,
                            undatedBytes: nil, undatedSince: nil, swapBytes: swap, events: events)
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
    store.refresh()
    try await settle(store)
    guard case .empty = store.phase else { Issue.record("Expected an empty state"); return }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)

    let file = folder.appendingPathComponent("history.sqlite3"), bytes = Data(repeating: 65, count: 8192)
    #expect(FileManager.default.createFile(atPath: file.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
    let damaged = Store(directory: folder)
    damaged.refresh()
    try await settle(damaged)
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
@MainActor @Test func headlinesKeepTheirWords() {
    let styled = Headline.styled("Much higher than usual today", emphasis: "Much higher", size: 20)
    #expect(String(styled.characters) == "Much higher than usual today")
    #expect(styled.runs.count == 2)
    #expect(Headline.styled("Learning what is normal", emphasis: "higher", size: 20).runs.count == 1)
    #expect(Headline.styled("No writes yet", emphasis: nil, size: 20).runs.count == 1)
}

@MainActor private func settle(_ store: Store, after previous: Date? = nil) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while store.refreshed == previous && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(store.refreshed != previous)
}

@MainActor @Test func swapAloneAppearsInThePanel() throws {
    let folder = try directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(directory: folder)
    func height(_ swap: UInt64) -> CGFloat {
        let panel = GlancePage(store: store, page: page(events: [], now: midnight, swap: swap), navigator: Navigator())
        return NSHostingView(rootView: panel.frame(width: 348)).fittingSize.height
    }
    #expect(height(163_840_000) > height(0))
}

@MainActor @Test func realWritersCannotCollideWithSummaryRows() {
    let apps = [Palette.other, Palette.swapping, GlanceWriters.unmatched, "Other", "Editor", "Viewer"].enumerated().map { index, name in
        AppUsage(name: name, kind: .app, category: .other, note: nil, bundle: nil, writtenBytes: UInt64(100 - index),
                 typicalDayBytes: nil, daysSeen: 1, firstSeen: midnight, lastSeen: midnight)
    }
    for overview in [page(events: [], now: midnight, swap: 500, apps: apps).overview,
                     page(events: [], now: midnight, total: 1000, apps: apps).overview] {
        let rows = GlanceWriters.rows(overview)
        #expect(Set(rows.map(\.id)).count == rows.count)
    }
}

@MainActor @Test func theChartNeverAssignsOtherDiskBytesToTheSSD() {
    let point = Investigation.Point(start: midnight, end: midnight.addingTimeInterval(30), awakeSeconds: 30,
                                    writtenBytes: 2_000_000_000, swapBytes: 500_000_000,
                                    sources: [.init(name: "Finder", writtenBytes: 3_000_000_000)], slept: false)
    let parts = TimelineChart.parts(point, leaders: ["Finder"])
    #expect(parts.reduce(UInt64(0)) { $0 + $1.1 } == point.writtenBytes)
    #expect(!parts.contains { $0.0 == "Finder" })

    let balanced = Investigation.Point(start: midnight, end: midnight.addingTimeInterval(30), awakeSeconds: 30,
                                       writtenBytes: 4_000_000_000, swapBytes: point.swapBytes, sources: point.sources, slept: false)
    let breakdown = TimelineChart.parts(balanced, leaders: ["Finder"])
    #expect(breakdown.map(\.1) == [3_000_000_000, 500_000_000, 500_000_000])
}

@MainActor @Test func theStatusLabelDistinguishesMissingMeasurementsFromZero() {
    let label = AppDelegate.statusLabel(page(events: [], now: midnight).overview)
    #expect(label.contains("No data"))
    #expect(!label.contains("0 B"))
    let idle = AppDelegate.statusLabel(page(events: [], now: midnight, today: 0).overview)
    #expect(idle.contains("0 B written today"))
}

@MainActor @Test func refreshingTheSameAppKeepsItsPageUntilFreshDataArrives() async throws {
    let folder = try directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let history = try History(directory: folder, compactIfNew: true)
    let store = Store(directory: folder)
    let view = AppView(store: store, navigator: Navigator(), name: "Editor")
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 180),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findScroll(child) { return scroll }
        }
        return nil
    }
    let now = Date()
    var original: NSScrollView?
    var height: CGFloat = 0
    for index in 1...2 {
        // Only the second write adds a busy-period section to the mounted page.
        let bytes: UInt64 = index == 1 ? 1000 : 3_000_000_000
        let end = now.addingTimeInterval(Double(index - 3) * 30), start = end.addingTimeInterval(-30)
        let block = BlockInterval(device: "ssd", start: start, end: end, elapsedSeconds: 30, bytesRead: 0,
                                  bytesWritten: bytes, readOperations: 0, writeOperations: 1, sleepGap: false)
        let frame = NativeFrame(time: end, intervalStart: start, coverage: ProcessCoverage(),
                                observedProcessWriteBytes: String(bytes), processes: [], block: [block], awakeSeconds: 30,
                                sources: [ActivitySource(name: "Editor", kind: .app, writtenBytes: bytes)], attributedWriteBytes: bytes)
        try history.append([], nativeWindow: NativeWindow([frame]))
        let previous = store.refreshed
        store.refresh(force: true)
        try await settle(store, after: previous)
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded()
        } while (findScroll(host)?.documentView?.frame.height ?? 0) <= height && ContinuousClock.now < deadline
        let scroll = try #require(findScroll(host))
        let size = try #require(scroll.documentView?.frame.height)
        #expect(size > height)
        if index == 1 {
            original = scroll
            height = size
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 40))
        } else {
            #expect(scroll === original)
            #expect(scroll.contentView.bounds.origin.y == 40)
        }
    }
}

@MainActor @Test func damagedHistoryDoesNotMeanNoWritesForAnApp() async throws {
    let folder = try directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(directory: folder)
    #expect(try await store.app("Finder") == nil)
    #expect(FileManager.default.createFile(atPath: folder.path + "/history.sqlite3", contents: Data(repeating: 65, count: 8192),
                                           attributes: [.posixPermissions: 0o600]))
    await #expect(throws: (any Error).self) { try await store.app("Finder") }
}

@MainActor @Test(arguments: [nil, "restart failed"] as [String?])
func monitoringAlwaysRefreshesAfterAnInFlightRead(_ error: String?) async throws {
    let folder = try directory()
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = Store(directory: folder)
    var reads = 0
    store.onChange = { _ in reads += 1 }
    // Schedule on the main actor at the end of the launchd delay, before the first read can finish.
    let problem = await store.changeMonitoring(waitForLaunchd: { store.refresh() }) { error }
    #expect(problem == error)
    #expect(reads == 2)
}

@MainActor @Test func hiddenWritersStayMatchedWhenThePanelTruncates() {
    let apps = (1...12).map {
        AppUsage(name: "Writer \($0)", kind: .app, category: .other, note: nil, bundle: nil, writtenBytes: 100,
                 typicalDayBytes: nil, daysSeen: 1, firstSeen: midnight, lastSeen: midnight)
    }
    var overview = page(events: [], now: midnight, total: 1500, apps: apps).overview
    overview.hiddenWriterBytes = 300
    let rows = GlanceWriters.rows(overview)
    #expect(rows.count <= 5)
    #expect(rows.reduce(UInt64(0)) { $0 + $1.bytes } == 1500)
    #expect(rows.last?.name == Palette.other)
    #expect(!rows.contains { $0.name == GlanceWriters.unmatched })

    overview.hiddenWriterBytes = 100
    let partial = GlanceWriters.rows(overview)
    #expect(partial.count == 5 && partial.last?.name == GlanceWriters.unmatched && partial.last?.bytes == 200)
    #expect(partial.reduce(UInt64(0)) { $0 + $1.bytes } == 1500)
}
