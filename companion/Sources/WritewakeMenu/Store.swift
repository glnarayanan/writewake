import AppKit
import Observation
import SwiftUI
import WritewakeCore

/// Everything the views show, computed off the main thread from one read of the history.
struct Page: Sendable {
    let overview: Overview
    let days: [DayUsage]
    let events: [ActivityEvent]
    let apps: [AppUsage]
    let since: Date?
}

struct AppPage: Sendable {
    let usage: AppUsage
    let days: [DayBytes]
    let events: [ActivityEvent]
}

enum Period: Hashable, Sendable {
    case event(String)
    case range(Date, Date)

    static func day(_ day: Date) -> Period { .range(day, Calendar.current.date(byAdding: .day, value: 1, to: day) ?? day) }
}

enum MenuValue: String, CaseIterable, Identifiable {
    case icon, today, day
    var id: String { rawValue }
    var title: String {
        switch self {
        case .icon: "Icon only"
        case .today: "Written today"
        case .day: "Written in 24 hours"
        }
    }
}

@MainActor @Observable
final class Store {
    enum Phase {
        case loading
        /// No history exists yet.
        case empty
        case ready(Page)
        case failed(String)
    }

    private(set) var phase: Phase = .loading
    private(set) var refreshed: Date?
    let directory: URL
    var onChange: ((Page?) -> Void)?

    private var stamp: [Date]?
    private var task: Task<Void, Never>?

    init(directory: URL) { self.directory = directory }

    var page: Page? { if case .ready(let page) = phase { page } else { nil } }

    /// Reads again only when the watcher saved something, or the clock moved enough to matter.
    func refresh(force: Bool = false) {
        guard task == nil else { return }
        let current = Self.modified(directory)
        let watching = MonitorStatus.isWatching(directory)
        if !force, current == stamp, let refreshed, Date().timeIntervalSince(refreshed) < 900,
           page.map({ ($0.overview.monitor.state == .stopped) == !watching }) ?? false { return }
        let directory = directory
        task = Task {
            let result = await Task.detached(priority: .utility) { Self.load(directory) }.value
            phase = result
            stamp = current
            refreshed = Date()
            task = nil
            onChange?(page)
        }
    }

    private static func modified(_ directory: URL) -> [Date] {
        ["history.sqlite3", "history.sqlite3-wal"].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent($0).path))?[.modificationDate] as? Date
        }
    }

    nonisolated private static func open(_ directory: URL) throws -> Insights? {
        // The regular opener never creates, migrates or moves a history.
        try History.existing(in: directory).map { try Insights($0, directory: directory, readable: Readable(locale: .current)) }
    }

    nonisolated private static func load(_ directory: URL) -> Phase {
        do {
            guard let insights = try open(directory) else { return .empty }
            return .ready(Page(overview: insights.overview(), days: insights.days, events: insights.events.reversed(),
                               apps: insights.apps(from: insights.now.addingTimeInterval(-30 * 86400)), since: insights.recordedSince))
        } catch { return .failed(error.localizedDescription) }
    }

    func investigate(_ period: Period) async -> Result<Investigation, WritewakeError> {
        let directory = directory
        return await Task.detached(priority: .userInitiated) {
            do {
                guard let insights = try Self.open(directory) else { throw WritewakeError("No history is recorded yet.") }
                switch period {
                case .event(let id):
                    guard let event = insights.event(id) else { throw WritewakeError("This busy period is no longer in the history.") }
                    return .success(try insights.investigate(event))
                case .range(let from, let to): return .success(try insights.investigate(from: from, to: to))
                }
            } catch { return .failure(WritewakeError(error.localizedDescription)) }
        }.value
    }

    func changeMonitoring(waitForLaunchd: () async -> Void = { try? await Task.sleep(for: .seconds(2)) },
                          _ action: () async -> String?) async -> String? {
        // A failed restart can still have stopped the watcher.
        let failure = await action()
        // Give launchd time to update the lock, then read again even if a refresh was in flight.
        await waitForLaunchd()
        await task?.value
        refresh(force: true)
        await task?.value
        return failure
    }

    func app(_ name: String) async throws -> AppPage? {
        let directory = directory
        return try await Task.detached(priority: .userInitiated) { () throws -> AppPage? in
            guard let insights = try Self.open(directory),
                  let usage = insights.apps(from: insights.now.addingTimeInterval(-30 * 86400)).first(where: { $0.name == name })
            else { return nil }
            return AppPage(usage: usage, days: insights.appDays(name).map { DayBytes(day: $0.day, bytes: $0.bytes) },
                           events: insights.events.filter { $0.topSources.contains(name) }.reversed())
        }.value
    }
}

/// Where a window is looking. Shared so the menu can open the window on a given event.
@MainActor @Observable
final class Navigator {
    enum Place: Hashable {
        case days
        case period(Period)
        case app(String)
    }
    var place: Place? = .days
    var openWindow: () -> Void = {}
    var openSettings: () -> Void = {}

    func show(_ place: Place) {
        self.place = place
        openWindow()
    }
}

enum Preference {
    static let menuValue = "menuValue"
    static let opened = "opened"
    static let notify = "notify"
    static let lastEvent = "lastNotifiedEvent"
    static let lastProblem = "lastNotifiedProblem"
}
