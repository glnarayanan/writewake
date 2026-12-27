import Foundation

public struct SSDHealth: Codable, Sendable {
    public enum Level: String, Codable, Sendable { case good, attention, unknown }
    public let level: Level
    public let headline: String
    public let reasons: [String]
    public let model: String?
    public let checked: Date?
    public let lifetimeWrittenBytes: UInt64?
    public let percentageUsed: Int?
    public let temperature: Int?
    /// Average bytes a day over the recorded history, for judging wear.
    public let averageDailyBytes: UInt64?
    /// Years to write the current lifetime total again at the recent average.
    public let yearsToRepeatLifetime: Double?

    /// Puts the lifetime total in proportion. It never predicts a failure date.
    public var outlook: String? {
        guard level == .good, let years = yearsToRepeatLifetime, let daily = averageDailyBytes, years >= 1 else { return nil }
        let whole = Int(years.rounded())
        return "At the recent \(Readable.bytes(daily)) a day, doubling the lifetime total would take about \(whole) year\(whole == 1 ? "" : "s")."
            + (years >= 2 && (percentageUsed ?? 100) <= 10 ? " Wear is not a concern." : "")
    }
}

public struct AppUsage: Codable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let kind: SourceKind
    public let category: SourceCategory
    public let note: String?
    public let bundle: String?
    public let writtenBytes: UInt64
    /// Median over the complete days this source wrote anything. Nil until there are three such days.
    public let typicalDayBytes: UInt64?
    public let daysSeen: Int
    public let firstSeen: Date
    public let lastSeen: Date
}

public struct Overview: Codable, Sendable {
    public var version = 1
    public let asOf: Date
    public let monitor: MonitorStatus
    public let health: SSDHealth
    public let last24HoursBytes: UInt64?
    public let todayBytes: UInt64?
    /// What the Mac had normally written by this time of day.
    public let usualByNowBytes: UInt64?
    public let usualDayBytes: UInt64?
    public let level: ActivityLevel
    public let verdict: String
    public let days: [DayUsage]
    public let apps: [AppUsage]
    // Keep the version 1 summary payload capped at twelve writers.
    var hiddenWriterBytes: UInt64 = 0
    public var allWriterBytes: UInt64 {
        apps.reduce(swapBytes + hiddenWriterBytes) { $0 + $1.writtenBytes }
    }

    private enum CodingKeys: String, CodingKey {
        case version, asOf, monitor, health, last24HoursBytes, todayBytes, usualByNowBytes, usualDayBytes
        case level, verdict, days, apps, explainedShare, includesOtherDisks, undatedBytes, undatedSince, swapBytes, events
    }

    /// Share of the last 24 hours that all known apps, services and swap account for.
    public let explainedShare: Double?
    /// Apps wrote clearly more than the SSD recorded, so other disks are among their totals.
    public let includesOtherDisks: Bool
    /// Written while monitoring was off, across more than one day or the last 24 hours. In no total above.
    public let undatedBytes: UInt64?
    public let undatedSince: Date?
    public let swapBytes: UInt64
    public let events: [ActivityEvent]

    /// Shared words, so both interfaces explain it the same way.
    public var undatedNote: String? {
        undatedBytes.flatMap { $0 < 100_000_000 ? nil
            : "Another \(Readable.bytes($0)) was written while monitoring was off or the Mac restarted. Its day is unknown, so it is not counted here." }
    }
    public static let otherDisksNote = "Apps wrote more than the SSD recorded, so some of this probably went to other disks."
}

/// Answers questions about one history. It loads the evidence once and only reads.
public final class Insights {
    public let now: Date
    public let readable: Readable
    public let monitor: MonitorStatus
    let history: History
    let samples: [StorageSample]
    let windows: [NativeWindow]
    let slices: [Slice]
    let marks: [IncidentReference]
    let lookbackDays: Int
    private(set) public lazy var events: [ActivityEvent] = buildEvents()
    private(set) public lazy var days: [DayUsage] = ActivityBuilder.days(slices, calendar: readable.calendar)

    public init(_ history: History, directory: URL, lookbackDays: Int = 30, readable: Readable = Readable(),
                now: Date = Date(), clock: PilotClock? = nil) throws {
        self.history = history
        self.readable = readable
        self.now = now
        self.lookbackDays = lookbackDays
        let since = now.addingTimeInterval(-Double(lookbackDays) * 86400)
        // Clock changes can save a reading in the future, or a batch that ends before it starts.
        samples = try history.samples(since: since).filter { $0.time <= now.addingTimeInterval(300) }
        windows = try history.windows(since: since, limit: 100_000).reversed().filter { $0.end > $0.start && $0.end <= now.addingTimeInterval(300) }
        marks = try history.anomalyMarks(since: since)
        slices = ActivityBuilder.slices(samples, windows: windows)
        monitor = .evaluate(latest: samples.last, lastWindowEnd: windows.last?.end,
                            watching: MonitorStatus.isWatching(directory),
                            now: clock ?? .now(boot: NativeCollectors.bootIdentity()))
    }

    public var recordedSince: Date? { slices.first?.start }
    public var recordedUntil: Date? { slices.last?.end }
    /// Older readings are kept as hourly totals, which can hide a short burst.
    var detailedSince: Date? {
        slices.last { !$0.unmonitored && ($0.awake ?? 0) > 900 }?.end ?? recordedSince
    }

    /// Writes from a stretch without monitoring that covers several days, so no day can claim them.
    public func undated(from: Date) -> (bytes: UInt64, start: Date, end: Date)? {
        let calendar = readable.calendar
        let loose = slices.filter { $0.unmonitored && $0.end > from && !calendar.isDate($0.start, inSameDayAs: $0.end) && $0.bytes > 0 }
        guard let first = loose.first, let last = loose.last else { return nil }
        return (loose.reduce(0) { $0 + $1.bytes }, first.start, max(first.end, last.end))
    }

    // MARK: Usual activity

    struct Baseline {
        let bytes: [Double]
        var median: Double { ActivityBuilder.median(bytes) ?? 0 }

        func level(_ value: Double) -> ActivityLevel {
            guard let q1 = ActivityBuilder.quantile(bytes, 0.25), let q3 = ActivityBuilder.quantile(bytes, 0.75) else { return .learning }
            if value > max(q3 + 1.5 * (q3 - q1), median * 2) { return .veryHigh }
            if value > q3, value > median * 1.25 { return .high }
            return value < q1 && value < median * 0.75 ? .quiet : .typical
        }
    }

    /// Recorded days outside the period in question, today excluded because it is not over.
    /// Partly recorded days count only when there are few others.
    private func otherDays(_ from: Date, _ to: Date) -> [DayUsage] {
        let start = readable.calendar.startOfDay(for: from), today = readable.calendar.startOfDay(for: now)
        let rows = days.filter { ($0.day < start || $0.day > to) && $0.day < today && $0.awakeSeconds >= 600 }
        let complete = rows.filter(\.complete)
        return complete.count >= 5 ? complete : rows
    }

    /// Fewer than five usable days say little about what is usual.
    func baseline(outside from: Date, _ to: Date) -> Baseline? {
        let rows = otherDays(from, to)
        return rows.count < 5 ? nil : Baseline(bytes: rows.map { Double($0.writtenBytes) })
    }

    private func baselineByNow() -> Baseline? {
        let elapsed = now.timeIntervalSince(readable.calendar.startOfDay(for: now))
        let rows = otherDays(now, now)
        guard rows.count >= 5 else { return nil }
        let known = slices.filter { !$0.unmonitored || readable.calendar.isDate($0.start, inSameDayAs: $0.end) }
        return Baseline(bytes: rows.map { day in
            known.reduce(0) { total, slice in
                let offset = slice.anchor.timeIntervalSince(day.day)
                return offset >= 0 && offset < elapsed ? total + Double(slice.bytes) : total
            }
        })
    }

    // MARK: Events

    private func buildEvents() -> [ActivityEvent] {
        var used: Set<String> = []
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = readable.calendar.timeZone
        format.dateFormat = "MMdd-HHmm"
        return ActivityBuilder.runs(slices).map { run in
            let start = run.first!.activeStart, end = run.last!.end
            var id = format.string(from: start)
            while !used.insert(id).inserted { id += "b" }
            return ActivityEvent(
                id: id, start: start, end: end,
                awakeSeconds: run.reduce(0) { $0 + ($1.awake ?? 0) },
                writtenBytes: run.reduce(0) { $0 + $1.bytes },
                swapBytes: run.reduce(0) { $0 + ($1.swap ?? 0) },
                // Seconds of awake time do not support a rate worth quoting.
                peakBytesPerHour: run.filter { ($0.awake ?? 0) >= 60 }.compactMap(\.bytesPerHour).max(),
                afterWake: woke(before: start),
                ongoing: run.endIndex == slices.endIndex && now.timeIntervalSince(end) < 1200 && monitor.state == .running,
                topSources: usage(from: run.first!.start, to: end).rows
                    .filter { $0.kind != .kernel }.prefix(3).map(\.title),
                alerts: marks.count { $0.time > start && $0.time <= end.addingTimeInterval(60) })
        }
    }

    func woke(before date: Date) -> Bool {
        slices.contains { slice in
            guard slice.slept, !slice.unmonitored else { return false }
            let wake = slice.activeStart
            return wake <= date.addingTimeInterval(1) && date.timeIntervalSince(wake) <= 600
        }
    }

    /// Accepts an event ID, or a local date and time that falls in or near an event.
    public func event(_ id: String) -> ActivityEvent? {
        if ["latest", "last"].contains(id.lowercased()) { return events.last }
        if let exact = events.last(where: { $0.id == id }) { return exact }
        guard let date = parse(id) else { return nil }
        return event(near: date)
    }

    public func event(near date: Date) -> ActivityEvent? {
        events.last { $0.start.addingTimeInterval(-600) <= date && date <= $0.end.addingTimeInterval(1200) }
    }

    /// Local times: 14:05, 2026-12-24, "2026-12-24 14:05", 1224-1405, yesterday.
    public func parse(_ text: String) -> Date? {
        let calendar = readable.calendar
        let today = calendar.startOfDay(for: now)
        switch text.lowercased() {
        case "now": return now
        case "today": return today
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        default: break
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.isLenient = false
        for pattern in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd"] {
            format.dateFormat = pattern
            if let date = format.date(from: text) { return date }
        }
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        for pattern in ["HH:mm", "HH:mm:ss", "MMdd-HHmm", "MM-dd HH:mm"] {
            format.dateFormat = pattern
            guard let parsed = format.date(from: text) else { continue }
            var parts = calendar.dateComponents([.month, .day, .hour, .minute, .second], from: parsed)
            let current = calendar.dateComponents([.year, .month, .day], from: now)
            parts.year = current.year
            if pattern.hasPrefix("HH") { parts.month = current.month; parts.day = current.day }
            guard let date = calendar.date(from: parts) else { continue }
            if date <= now { return date }
            // A time later than now means the previous day, and a later date the previous year.
            return calendar.date(byAdding: pattern.hasPrefix("HH") ? .day : .year, value: -1, to: date)
        }
        return nil
    }

    // MARK: Apps

    struct SourceRow {
        var title: String
        var kind: SourceKind
        var category: SourceCategory
        var note: String?
        var bundle: String?
        var bytes: UInt64
    }

    static func row(_ name: String, kind: SourceKind, bundle: String?, bytes: UInt64) -> SourceRow {
        let label = SourceLabel.of(name, kind: kind)
        return SourceRow(title: label.title, kind: label.kind, category: label.category, note: label.note, bundle: bundle, bytes: bytes)
    }

    static func rows(_ contributors: [NativeWindow.Contributor]) -> [SourceRow] {
        contributors.map {
            row($0.application ?? $0.name ?? "Unidentified process", kind: $0.application == nil ? .tool : .app,
                bundle: $0.bundleIdentifier, bytes: UInt64($0.observedWriteBytes) ?? 0)
        }
    }

    static func merge(_ rows: [SourceRow]) -> [SourceRow] {
        var totals: [String: SourceRow] = [:]
        for row in rows where row.bytes > 0 {
            if totals[row.title] == nil { totals[row.title] = row }
            else {
                totals[row.title]?.bytes += row.bytes
                if row.kind == .app { totals[row.title]?.kind = .app }
                if totals[row.title]?.bundle == nil { totals[row.title]?.bundle = row.bundle }
            }
        }
        return totals.values.sorted { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.title < $1.title }
    }

    /// Writers in a period from saved batches. The span can exceed the request, because older
    /// batches keep only totals.
    func usage(from: Date, to: Date) -> (rows: [SourceRow], span: ClosedRange<Date>?) {
        var rows: [SourceRow] = []
        var span: ClosedRange<Date>?
        func extend(_ start: Date, _ end: Date) {
            let low = min(start, end), high = max(start, end)
            span = min(span?.lowerBound ?? low, low)...max(span?.upperBound ?? high, high)
        }
        let middle = from.addingTimeInterval(to.timeIntervalSince(from) / 2)
        for window in windows where window.end > from && window.start < to {
            if let activity = window.activity {
                var included: [Int] = []
                for index in activity.ends.indices {
                    let end = activity.ends[index], start = index == 0 ? 0 : activity.ends[index - 1]
                    let point = window.start.addingTimeInterval((start + end) / 2)
                    if point >= from, point <= to { included.append(index) }
                }
                guard let first = included.first, let last = included.last else { continue }
                extend(window.start.addingTimeInterval(first == 0 ? 0 : activity.ends[first - 1]),
                       window.start.addingTimeInterval(activity.ends[last]))
                let whole = included.count == activity.ends.count
                rows += activity.sources.map { source in
                    Self.row(source.name, kind: source.kind, bundle: source.bundle, bytes: whole ? source.writtenBytes
                        : included.reduce(0) { $0 + source.series[$1] * 1000 })
                }
            } else {
                let center = window.start.addingTimeInterval(window.end.timeIntervalSince(window.start) / 2)
                guard (center >= from && center <= to) || (window.start <= middle && window.end >= middle) else { continue }
                extend(window.start, window.end)
                rows += Self.rows(window.contributors)
            }
        }
        return (Self.merge(rows), span)
    }

    struct SourceHistory {
        var first: Date
        var last: Date
        var days: [Date: UInt64] = [:]
        /// Leaves out an unfinished day, which would pull the middle down or up.
        func typical(excluding today: Date? = nil) -> UInt64? {
            let known = days.filter { $0.key != today }.values
            return known.count < 3 ? nil : ActivityBuilder.median(known.map { Double($0) }).map { UInt64($0) }
        }
    }

    /// Each source's activity by day.
    func sourceHistory(where include: (NativeWindow) -> Bool = { _ in true }) -> [String: SourceHistory] {
        var result: [String: SourceHistory] = [:]
        for window in windows where include(window) {
            let rows = window.activity.map { activity in
                Self.separatingSwap(activity.sources.map { Self.row($0.name, kind: $0.kind, bundle: $0.bundle, bytes: $0.writtenBytes) },
                                    swap: activity.swapBytes)
            }
                ?? Self.rows(window.contributors)
            let day = readable.calendar.startOfDay(for: window.end)
            for row in rows where row.bytes > 0 {
                var entry = result[row.title] ?? SourceHistory(first: window.start, last: window.end)
                entry.last = max(entry.last, window.end)
                entry.days[day, default: 0] += row.bytes
                result[row.title] = entry
            }
        }
        return result
    }

    /// Kernel writes include swap. Report swap apart, so the rest is file system bookkeeping.
    static func separatingSwap(_ rows: [SourceRow], swap: UInt64) -> [SourceRow] {
        merge(rows.map { row in
            var row = row
            if row.kind == .kernel { row.bytes = row.bytes > swap ? row.bytes - swap : 0 }
            return row
        })
    }

    /// Per-app totals cover every disk. Clearly more than the SSD's own count means other disks took part.
    static func exceeds(_ attributed: UInt64, measured: UInt64) -> Bool {
        attributed > measured + max(measured / 10, 50_000_000)
    }

    public func apps(from: Date, to: Date? = nil) -> [AppUsage] {
        let end = to ?? now
        let past = sourceHistory(), today = readable.calendar.startOfDay(for: now)
        let swap = slices.filter { $0.dated(from: from) && $0.anchor <= end }.reduce(0) { $0 + ($1.swap ?? 0) }
        return Self.separatingSwap(usage(from: from, to: end).rows, swap: swap).map { row in
            let entry = past[row.title]
            return AppUsage(name: row.title, kind: row.kind, category: row.category, note: row.note, bundle: row.bundle,
                            writtenBytes: row.bytes, typicalDayBytes: entry?.typical(excluding: today), daysSeen: entry?.days.count ?? 0,
                            firstSeen: entry?.first ?? from, lastSeen: entry?.last ?? end)
        }
    }

    public func totals(from: Date, to: Date? = nil) -> (written: UInt64, swap: UInt64) {
        slices.reduce(into: (0, 0)) { total, slice in
            guard slice.dated(from: from), slice.anchor <= to ?? now else { return }
            total.0 += slice.bytes
            total.1 += slice.swap ?? 0
        }
    }

    public func anomaly(_ id: UUID) throws -> Anomaly? {
        try history.anomaly(history.incidents(id: id).first?.anomalyID ?? id)
    }

    /// One source's writes for each recorded day.
    public func appDays(_ name: String) -> [(day: Date, bytes: UInt64)] {
        let match = sourceHistory().first { $0.key.compare(name, options: .caseInsensitive) == .orderedSame }
        return (match?.value.days ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    // MARK: Overview

    public func health() -> SSDHealth {
        guard let sample = samples.last(where: { $0.smart?.counters.isEmpty == false }), let smart = sample.smart else {
            return SSDHealth(level: .unknown, headline: "SSD health is not available yet",
                             reasons: ["No health reading is stored. The smartctl tool from smartmontools supplies it."], model: nil,
                             checked: nil, lifetimeWrittenBytes: nil, percentageUsed: nil, temperature: nil,
                             averageDailyBytes: nil, yearsToRepeatLifetime: nil)
        }
        func number(_ key: String) -> Int? { smart.counters[key].flatMap(Int.init) }
        var reasons: [String] = []
        if smart.passed == false { reasons.append("The SSD reports that its own health check failed.") }
        if let warning = number("critical_warning"), warning != 0 { reasons.append("The SSD has raised a critical warning.") }
        if let spare = number("available_spare"), let limit = number("available_spare_threshold"), spare < limit {
            reasons.append("Spare capacity is down to \(spare)%, below the drive's limit of \(limit)%.")
        }
        if let used = number("percentage_used"), used >= 90 { reasons.append("The SSD has used \(used)% of its rated endurance.") }
        if let errors = number("media_errors"), errors > 0 { reasons.append("The SSD has recorded \(errors) media errors.") }
        let level: SSDHealth.Level = !reasons.isEmpty ? .attention : smart.passed == true ? .good : .unknown
        let lifetime = smart.lifetimeWriteBytes.flatMap(UInt64.init)
        let first = slices.first?.start, last = slices.last?.end
        var average: Double?
        if let first, let last, last.timeIntervalSince(first) >= 3 * 86400 {
            average = Double(slices.reduce(0) { $0 + $1.bytes }) / (last.timeIntervalSince(first) / 86400)
        }
        return SSDHealth(level: level,
                         headline: level == .good ? "Your SSD is healthy" : level == .attention ? "Your SSD needs attention"
                            : "The SSD did not report a health result",
                         reasons: reasons, model: smart.model, checked: sample.time, lifetimeWrittenBytes: lifetime,
                         percentageUsed: number("percentage_used"), temperature: number("temperature"),
                         averageDailyBytes: average.map { UInt64($0) },
                         yearsToRepeatLifetime: average.flatMap { average in
                             lifetime.flatMap { average > 0 ? Double($0) / average / 365.25 : nil }
                         })
    }

    public func overview() -> Overview {
        let today = readable.calendar.startOfDay(for: now), dayAgo = now.addingTimeInterval(-86400)
        let recent = slices.filter { $0.dated(from: dayAgo) }
        let last24 = recent.reduce(0) { $0 + $1.bytes }
        let written = slices.filter { $0.dated(from: today) }.reduce(0) { $0 + $1.bytes }
        let swap = recent.reduce(0) { $0 + ($1.swap ?? 0) }
        let usualDay = baseline(outside: now, now), byNow = baselineByNow()
        var level: ActivityLevel = .learning
        if let usualDay, let byNow {
            level = byNow.level(Double(written))
            // Early in the day a small burst beats every earlier morning. Judge the size as well.
            if [.high, .veryHigh].contains(level), Double(written) < usualDay.median * 0.5 { level = .typical }
            if level == .high, usualDay.level(Double(written)) == .veryHigh { level = .veryHigh }
        }
        let apps = apps(from: dayAgo)
        let explained = apps.reduce(0) { $0 + $1.writtenBytes } + swap
        let spills = Self.exceeds(explained, measured: last24)
        let undated = slices.filter { $0.unmonitored && $0.end > dayAgo && !$0.dated(from: dayAgo) && $0.bytes > 0 }
        let verdict: String
        switch level {
        case _ where slices.isEmpty: verdict = monitor.isHealthy ? "Your first numbers appear about five minutes after monitoring starts" : "No writes are recorded yet"
        case .learning: verdict = "Learning what is normal for this Mac"
        case .quiet: verdict = "Quieter than usual so far today"
        case .typical: verdict = "Within the usual range for this Mac"
        case .high: verdict = "Higher than usual today"
        case .veryHigh: verdict = "Much higher than usual today"
        }
        return Overview(asOf: now, monitor: monitor, health: health(),
                        last24HoursBytes: slices.isEmpty ? nil : last24, todayBytes: slices.isEmpty ? nil : written,
                        usualByNowBytes: byNow.map { UInt64($0.median) }, usualDayBytes: usualDay.map { UInt64($0.median) },
                        level: level, verdict: verdict, days: Array(days.suffix(14)), apps: Array(apps.prefix(12)),
                        hiddenWriterBytes: apps.dropFirst(12).reduce(0) { $0 + $1.writtenBytes },
                        explainedShare: last24 == 0 || apps.isEmpty || spills ? nil : min(1, Double(explained) / Double(last24)),
                        includesOtherDisks: spills, undatedBytes: undated.isEmpty ? nil : undated.reduce(0) { $0 + $1.bytes },
                        undatedSince: undated.first?.start,
                        swapBytes: swap, events: events.filter { $0.end >= now.addingTimeInterval(-7 * 86400) }.reversed())
    }
}
