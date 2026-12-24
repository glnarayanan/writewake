import Foundation

/// What happened in one period, with the evidence behind each statement.
public struct Investigation: Codable, Sendable {
    public enum Confidence: String, Codable, Sendable { case high, medium, low }

    public struct Contributor: Codable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let kind: SourceKind
        public let category: SourceCategory
        public let note: String?
        public let bundle: String?
        public let writtenBytes: UInt64
        /// Share of all SSD writes in the period. Nil when the app evidence covers a longer span.
        public let share: Double?
        public let typicalDayBytes: UInt64?
        /// Busy periods, this one included, in which the source was a leading writer.
        public let busyPeriods: Int
        public let firstSeenHere: Bool
    }

    public struct Point: Codable, Sendable, Identifiable {
        public var id: Date { start }
        public let start: Date
        public let end: Date
        public let awakeSeconds: Double
        public let writtenBytes: UInt64
        public let swapBytes: UInt64
        public let sources: [Named]
        /// The Mac was asleep for part of this stretch.
        public let slept: Bool

        init(start: Date, end: Date, awakeSeconds: Double, writtenBytes: UInt64, swapBytes: UInt64, sources: [Named], slept: Bool) {
            (self.start, self.end, self.awakeSeconds, self.writtenBytes) = (start, end, awakeSeconds, writtenBytes)
            (self.swapBytes, self.sources, self.slept) = (swapBytes, sources, slept)
        }

        /// A stretch with nothing recorded.
        public init(start: Date, end: Date) {
            self.init(start: start, end: end, awakeSeconds: 0, writtenBytes: 0, swapBytes: 0, sources: [], slept: false)
        }
    }

    public struct Named: Codable, Sendable { public let name: String; public let writtenBytes: UInt64 }

    /// The timeline added up into equal blocks of the local day, for drawing long periods.
    /// A stretch counts in the block that holds its middle, so totals stay exact.
    public func blocks(of seconds: TimeInterval, calendar: Calendar = .current) -> [Point] {
        let origin = calendar.startOfDay(for: start)
        let grouped = Dictionary(grouping: timeline) { point in
            Int(((point.start.timeIntervalSince(origin) + point.end.timeIntervalSince(origin)) / 2 / seconds).rounded(.down))
        }
        return grouped.sorted { $0.key < $1.key }.map { key, points in
            var sources: [String: UInt64] = [:]
            for source in points.flatMap(\.sources) { sources[source.name, default: 0] += source.writtenBytes }
            let first = origin.addingTimeInterval(Double(key) * seconds)
            return Point(start: first, end: first.addingTimeInterval(seconds), awakeSeconds: points.reduce(0) { $0 + $1.awakeSeconds },
                         writtenBytes: points.reduce(0) { $0 + $1.writtenBytes }, swapBytes: points.reduce(0) { $0 + $1.swapBytes },
                         sources: sources.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { Named(name: $0.key, writtenBytes: $0.value) },
                         slept: points.contains(where: \.slept))
        }
    }

    public struct Finding: Codable, Sendable, Identifiable {
        public enum Topic: String, Codable, Sendable {
            case size, contributors, memory, wake, restart, updates, sync, indexing, newApp = "new-app", pattern, gap, wear
        }
        public var id: String { topic.rawValue + text }
        public let topic: Topic
        public let text: String
        /// "measured" comes straight from counters. "inferred" is a likely reading of them.
        public let basis: String
        public let confidence: Confidence
    }

    public struct Coverage: Codable, Sendable {
        /// Share of the period's awake time with SSD measurements.
        public let measuredShare: Double
        /// Finest timing available, in seconds.
        public let resolutionSeconds: Double
        /// Whether macOS totals for system services and exited helpers were recorded.
        public let completeAttribution: Bool
        /// The app evidence can span more than the period in histories from older versions.
        public let contributorStart: Date?
        public let contributorEnd: Date?
        public let notes: [String]
    }

    public var version = 1
    public let eventID: String?
    public let start: Date
    public let end: Date
    public let awakeSeconds: Double
    public let writtenBytes: UInt64?
    public let peakBytesPerHour: Double?
    public let peakTime: Date?
    public let level: ActivityLevel
    public let headline: String
    public let summary: String
    public let contributors: [Contributor]
    public let swapBytes: UInt64?
    public let swapShare: Double?
    public let explainedBytes: UInt64?
    public let unexplainedBytes: UInt64?
    public let usualDayBytes: UInt64?
    public let attributionConfidence: Confidence
    public let timeline: [Point]
    public let findings: [Finding]
    public let similar: [ActivityEvent]
    public let nextSteps: [String]
    public let coverage: Coverage
    public let alerts: [UUID]
}

extension Insights {
    private struct Point {
        let start: Date, end: Date
        let awake: Double
        let bytes: UInt64
        let swap: UInt64
        let rows: [SourceRow]
        let slept: Bool
        var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }

    /// Short measurements inside a period: the stored timeline, or for older versions the
    /// frames kept with nearby rule hits.
    private func points(from: Date, to: Date) throws -> (rows: [Point], complete: Bool) {
        var result: [Point] = []
        var covered: [ClosedRange<Date>] = []
        for window in windows where window.end > from && window.start < to {
            guard let activity = window.activity else { continue }
            covered.append(window.start...window.end)
            for index in activity.ends.indices {
                let start = index == 0 ? window.start : window.start.addingTimeInterval(activity.ends[index - 1])
                let end = window.start.addingTimeInterval(activity.ends[index])
                let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
                guard middle >= from, middle <= to, let kilobytes = activity.ssd[index] else { continue }
                result.append(Point(start: start, end: end, awake: activity.awake[index], bytes: kilobytes * 1000,
                                    swap: (activity.swap[index] ?? 0) * 1000,
                                    rows: activity.sources.compactMap { source in
                                        source.series[index] == 0 ? nil : Self.row(source.name, kind: source.kind,
                                            bundle: source.bundle, bytes: source.series[index] * 1000)
                                    }, slept: end.timeIntervalSince(start) - activity.awake[index] > 2))
            }
        }
        let complete = !result.isEmpty
        var seen: Set<Int> = []
        let anomalies = try history.anomalies(from: from, to: to.addingTimeInterval(1500))
        let frames = try anomalies.flatMap { $0.preceding + ($0.triggeringWindow ?? []) + [$0.triggering] }
            + history.followups(from: from, to: to.addingTimeInterval(60))
        for frame in frames {
            guard let start = frame.intervalStart, frame.mostlyInside(from, to),
                  !covered.contains(where: { $0.contains(frame.time) }),
                  seen.insert(Int(frame.time.timeIntervalSince1970 * 1000)).inserted else { continue }
            let written = frame.block.compactMap(\.bytesWritten)
            guard !written.isEmpty else { continue }
            let elapsed = frame.elapsedSeconds ?? frame.time.timeIntervalSince(start)
            let sources = frame.sources?.map { Self.row($0.name, kind: $0.kind, bundle: $0.bundle, bytes: $0.writtenBytes) }
                ?? frame.processes.map { Self.row($0.application ?? $0.name ?? "Unidentified process",
                                                  kind: $0.application == nil ? .tool : .app,
                                                  bundle: $0.bundleIdentifier, bytes: $0.writtenBytes) }
            result.append(Point(start: start, end: frame.time,
                                awake: frame.awakeSeconds ?? (frame.sleepGap == true ? min(elapsed, 30) : elapsed),
                                bytes: written.reduce(0, +), swap: (frame.swapOutPages ?? 0) * UInt64(getpagesize()),
                                rows: Self.merge(sources), slept: frame.sleepGap == true))
        }
        return (result.sorted { $0.start < $1.start }, complete)
    }

    public func investigate(_ event: ActivityEvent) throws -> Investigation {
        // Include the whole measured stretch, which can begin before the Mac woke.
        let first = slices.first { $0.activeStart == event.start }?.start ?? event.start
        return try investigate(from: first, to: event.end, event: event)
    }

    public func investigate(from: Date, to: Date) throws -> Investigation {
        guard from < to else { throw WritewakeError("The period must end after it starts") }
        guard let since = recordedSince, let until = recordedUntil else {
            throw WritewakeError("No SSD activity is recorded yet. Monitoring needs two readings about five minutes apart.")
        }
        guard to > since, from < until else {
            throw WritewakeError("Nothing is recorded for that period. This history covers "
                + readable.range(since, until, now: now) + ".")
        }
        return try investigate(from: from, to: min(to, now), event: nil)
    }

    private func investigate(from: Date, to: Date, event: ActivityEvent?) throws -> Investigation {
        let inside = slices.filter { $0.anchor >= from && $0.anchor <= to }
        // A short period can fall inside one longer stretch.
        let touching = inside.isEmpty ? slices.filter { $0.end > from && $0.start < to } : inside
        let (points, complete) = try points(from: from, to: to)
        let sliceAwake = touching.reduce(0) { $0 + ($1.awake ?? 0) }
        let pointAwake = points.reduce(0) { $0 + $1.awake }
        // Short measurements win when they cover the period. Otherwise the SSD counter does.
        let fine = pointAwake > 0 && pointAwake >= 0.9 * (inside.isEmpty ? min(sliceAwake, to.timeIntervalSince(from)) : sliceAwake)
        let useSlices = !fine && !touching.isEmpty
        let awake = useSlices ? sliceAwake : pointAwake
        let measured = useSlices ? touching.reduce(0) { $0 + $1.bytes } : points.reduce(0) { $0 + $1.bytes }
        let swapKnown = useSlices ? touching.contains { $0.swap != nil } : !points.isEmpty
        let swap = min(measured, useSlices ? touching.reduce(0) { $0 + ($1.swap ?? 0) } : points.reduce(0) { $0 + $1.swap })
        // A coarse total can reach well past the edges. Then name the period it really covers.
        var wider: ClosedRange<Date>?
        if event == nil, useSlices, let first = touching.first?.activeStart, let last = touching.last?.end,
           max(0, from.timeIntervalSince(first)) + max(0, last.timeIntervalSince(to)) > 0.1 * to.timeIntervalSince(from) {
            wider = min(first, from)...max(last, to)
        }
        let start = event?.start ?? wider?.lowerBound ?? max(from, (useSlices ? touching.first?.start : points.first?.start) ?? from)
        let end = wider?.upperBound ?? min(to, (useSlices ? touching.last?.end : points.last?.end) ?? to)
        // Nothing measured is different from nothing written.
        let hasData = !touching.isEmpty || !points.isEmpty

        // Who wrote. Frames beside the event are precise. Whole batches are the older fallback.
        let batches = usage(from: from, to: to)
        let framesCover = pointAwake >= 0.7 * max(awake, 1)
        var rows: [SourceRow]
        var span: ClosedRange<Date>?
        if complete || !framesCover {
            rows = batches.rows
            span = batches.span
        } else {
            rows = Self.merge(points.flatMap(\.rows))
            span = points.first.map { $0.start...points.last!.end }
        }
        rows = Self.separatingSwap(rows, swap: swap)
        let matched = span.map { $0.upperBound.timeIntervalSince($0.lowerBound) <= 1.5 * max(to.timeIntervalSince(from), 1) + 60 } ?? false
        let named = rows.reduce(0) { $0 + $1.bytes }
        let explained = matched && hasData ? min(measured, named + swap) : nil
        let unexplained = explained.map { measured - $0 }
        let explainedShare = explained.map { measured == 0 ? 1 : Double($0) / Double(measured) }
        let confidence: Investigation.Confidence = explainedShare.map { $0 >= 0.8 ? .high : $0 >= 0.5 ? .medium : .low } ?? .low

        let firstDay = readable.calendar.startOfDay(for: from)
        let past = sourceHistory { $0.end < from }
        let elsewhere = sourceHistory { $0.end < firstDay || readable.calendar.startOfDay(for: $0.end) > to }
        let historyDays = recordedSince.map { from.timeIntervalSince($0) / 86400 } ?? 0
        let leaders = events.map { $0.topSources.prefix(2) }
        let contributors = rows.prefix(12).map { row in
            Investigation.Contributor(
                name: row.title, kind: row.kind, category: row.category, note: row.note, bundle: row.bundle,
                writtenBytes: row.bytes,
                share: matched && measured > 0 ? min(1, Double(row.bytes) / Double(measured)) : nil,
                typicalDayBytes: elsewhere[row.title]?.typical(),
                busyPeriods: leaders.count { $0.contains(row.title) },
                // Older versions never saw system services, so only apps can be new.
                firstSeenHere: row.kind == .app && past[row.title] == nil && historyDays >= 3)
        }

        let timeline = Self.bucketed(timeline(points: points, slices: touching), limit: 120)
        let peak = timeline.filter { $0.awakeSeconds >= 10 }.max {
            Double($0.writtenBytes) / $0.awakeSeconds < Double($1.writtenBytes) / $1.awakeSeconds
        }
        let usual = baseline(outside: from, to)
        let level = level(measured, awake: awake, usual: usual, event: event)
        let similar = event.map { event in
            events.filter { $0.id != event.id && Double($0.writtenBytes) >= 0.5 * Double(event.writtenBytes) && $0.start < event.start }
        } ?? events.filter { $0.end > start && $0.start < end }

        var findings: [Investigation.Finding] = []
        func add(_ topic: Investigation.Finding.Topic, _ text: String, _ basis: String = "measured",
                 _ confidence: Investigation.Confidence = .high) {
            findings.append(.init(topic: topic, text: text, basis: basis, confidence: confidence))
        }
        let whole = max(measured, 1)
        func share(_ bytes: UInt64) -> String { Readable.percent(Double(bytes) / Double(whole)) }

        if hasData {
            if let usual, usual.median > 0, Double(measured) >= 0.1 * usual.median {
                let ratio = Double(measured) / usual.median
                add(.size, ratio >= 1.5 ? String(format: "This is %.1f times what this Mac normally writes in a whole day (%@).", ratio,
                                                 Readable.bytes(UInt64(usual.median)))
                    : "This is \(Readable.percent(ratio)) of what this Mac normally writes in a whole day (\(Readable.bytes(UInt64(usual.median)))).")
            }
            if let peak, timeline.count > 1, measured > 100_000_000 {
                add(.size, "Writing was fastest at \(readable.time(peak.start)), with \(Readable.bytes(peak.writtenBytes)) in \(Readable.duration(peak.awakeSeconds)).")
            }
            let top = contributors.filter { $0.kind != .kernel }.prefix(3)
            if let first = top.first {
                if matched {
                    add(.contributors, "\(first.name) wrote the most among recorded apps: \(Readable.bytes(first.writtenBytes)), \(share(first.writtenBytes)) of the total.")
                } else if let span {
                    add(.contributors, "App activity was only saved for \(readable.range(span.lowerBound, span.upperBound, now: now)), a longer span than this period. \(first.name) led with \(Readable.bytes(first.writtenBytes)).", "measured", .medium)
                }
            }
            if swapKnown, measured > 0 {
                let part = Double(swap) / Double(whole)
                if part >= 0.25 {
                    add(.memory, "macOS moved \(Readable.bytes(swap)) of memory to the SSD (\(share(swap)) of the total). The Mac was short of memory, and this was one of the main sources.")
                } else if part >= 0.05 {
                    add(.memory, "macOS moved \(Readable.bytes(swap)) of memory to the SSD (\(share(swap)) of the total). Memory pressure played a \(part >= 0.15 ? "noticeable" : "small") part.")
                } else if swap == 0 {
                    add(.memory, "No memory was swapped to the SSD.")
                } else {
                    add(.memory, "Memory swapping was not a significant factor (\(Readable.bytes(swap))).")
                }
            }
            if to.timeIntervalSince(from) < 6 * 3600, woke(before: start) {
                add(.wake, "It started within minutes of the Mac waking. Apps and sync services often catch up then.", "inferred", .medium)
            }
            if touching.contains(where: { $0.awake == nil }) {
                add(.restart, "The Mac restarted during this period, so the timing around the restart is unknown.")
            }
            for (category, topic, text) in [
                (SourceCategory.updates, Investigation.Finding.Topic.updates, "Software was being downloaded or installed"),
                (.sync, .sync, "File syncing was active"),
                (.indexing, .indexing, "Spotlight was updating its search index")
            ] {
                let bytes = rows.filter { $0.category == category }.reduce(0) { $0 + $1.bytes }
                if matched, bytes >= 200_000_000, Double(bytes) >= 0.03 * Double(whole) {
                    add(topic, "\(text) and wrote \(Readable.bytes(bytes)) (\(share(bytes))).")
                }
            }
            let new = contributors.prefix(8).filter { $0.firstSeenHere && $0.writtenBytes >= 20_000_000 }.map(\.name)
            if !new.isEmpty {
                add(.newApp, "\(Readable.list(new)) had not appeared among this Mac's recorded writers before. A first launch, update or import can write more than usual.", "inferred", .medium)
            }
            if let event {
                if similar.isEmpty {
                    if historyDays >= 3 {
                        add(.pattern, "Nothing of this size was recorded in the \(Int(historyDays.rounded())) days before it.")
                    }
                } else {
                    let last = readable.range(similar.last!.start, similar.last!.end, now: now), span = Int(historyDays.rounded())
                    let days = Set(similar.map { readable.calendar.startOfDay(for: $0.start) }).count
                    add(.pattern, similar.count == 1
                        ? "Something at least half this size happened once in the \(span) days before: \(last)."
                        : "Something at least half this size happened \(similar.count) times on \(days) day\(days == 1 ? "" : "s") in the \(span) days before. The latest was \(last).")
                }
                if let habit = habit(event) { add(.pattern, habit, "inferred", .medium) }
            }
        }

        var notes: [String] = []
        if let wider { notes.append("Only a total for \(readable.range(wider.lowerBound, wider.upperBound, now: now)) was recorded, so this covers more than you asked for.") }
        if !hasData { notes.append("No measurements were saved for this period.") }
        if let unexplained, let explainedShare, explainedShare < 0.9, unexplained >= 100_000_000 {
            add(.gap, "\(Readable.bytes(unexplained)) (\(share(unexplained))) cannot be matched to an app.", "measured", .high)
            notes.append(complete
                ? "Some writes are not charged to any app or service, such as those to other disk images."
                : "This period was recorded by a version that could not see system services or programs that had already quit. The unmatched part may belong to them, but it cannot be recovered.")
        }
        if rows.isEmpty, hasData { notes.append("No app activity was saved for this period.") }
        if touching.contains(where: \.slept) {
            notes.append("The Mac slept during part of this period. Writes are counted, but their exact minute is not known.")
        }
        if touching.contains(where: { $0.unmonitored && $0.awake != nil }) {
            notes.append("Monitoring was off or not reading for part of this period.")
        }
        if to.timeIntervalSince(now) > -1200, monitor.state == .running {
            notes.append("Readings are saved every 15 minutes, or within a few minutes of a burst, so the latest activity can still be missing.")
        }

        let resolution = points.isEmpty ? touching.map { $0.awake ?? 0 }.min() ?? 0
            : ActivityBuilder.median(points.map(\.awake)) ?? 0
        let wall = max(1, to.timeIntervalSince(from))
        let measuredWall = touching.reduce(0) { total, slice in
            total + max(0, min(slice.end, to).timeIntervalSince(max(slice.start, from)))
        }
        return Investigation(
            eventID: event?.id, start: start, end: end, awakeSeconds: awake, writtenBytes: hasData ? measured : nil,
            peakBytesPerHour: peak.map { Double($0.writtenBytes) / $0.awakeSeconds * 3600 }, peakTime: peak?.start,
            level: level,
            headline: headline(measured, awake: awake, hasData: hasData, event: event, similar: similar),
            summary: summary(contributors, swap: swap, measured: measured, matched: matched, unexplained: unexplained, hasData: hasData),
            contributors: contributors, swapBytes: swapKnown ? swap : nil,
            swapShare: swapKnown && measured > 0 ? Double(swap) / Double(measured) : nil,
            explainedBytes: explained, unexplainedBytes: unexplained, usualDayBytes: usual.map { UInt64($0.median) },
            attributionConfidence: confidence, timeline: timeline, findings: findings,
            similar: Array(similar.suffix(8).reversed()),
            nextSteps: nextSteps(contributors, event: event, similar: similar, swap: swap, measured: measured,
                                 explainedShare: explainedShare, complete: complete, hasData: hasData),
            coverage: .init(measuredShare: min(1, max(measuredWall / wall, fine ? pointAwake / wall : 0)),
                            resolutionSeconds: resolution, completeAttribution: complete,
                            contributorStart: span?.lowerBound, contributorEnd: span?.upperBound, notes: notes),
            alerts: marks.filter { $0.time > start && $0.time <= end.addingTimeInterval(60) }.map(\.id))
    }

    /// Fine points where they exist, and the measured stretch for the time they leave out.
    private func timeline(points: [Point], slices: [Slice]) -> [Investigation.Point] {
        func output(_ point: Point) -> Investigation.Point {
            .init(start: point.slept ? max(point.start, point.end.addingTimeInterval(-point.awake)) : point.start, end: point.end,
                  awakeSeconds: point.awake, writtenBytes: point.bytes, swapBytes: point.swap,
                  sources: Self.separatingSwap(point.rows, swap: point.swap).prefix(4).map { .init(name: $0.title, writtenBytes: $0.bytes) },
                  slept: point.slept)
        }
        var result: [Investigation.Point] = []
        var used: Set<Int> = []
        for slice in slices {
            let inside = points.indices.filter { points[$0].middle >= slice.start && points[$0].middle < slice.end }
            let bytes = inside.reduce(0) { $0 + points[$1].bytes }
            // Partly covered stretches keep the SSD total rather than a misleading fragment.
            if !inside.isEmpty, slice.awake.map({ inside.reduce(0) { $0 + points[$1].awake } >= 0.8 * $0 }) == true,
               Double(bytes) >= 0.7 * Double(slice.bytes) {
                result += inside.map { output(points[$0]) }
            } else {
                result.append(.init(start: slice.activeStart, end: slice.end, awakeSeconds: slice.awake ?? 0, writtenBytes: slice.bytes,
                                    swapBytes: slice.swap ?? 0, sources: [], slept: slice.slept))
            }
            used.formUnion(inside)
        }
        result += points.indices.filter { !used.contains($0) }.map { output(points[$0]) }
        return result.sorted { $0.start < $1.start }
    }

    private static func bucketed(_ rows: [Investigation.Point], limit: Int) -> [Investigation.Point] {
        guard rows.count > limit, let first = rows.first, let last = rows.last else { return rows }
        let span = last.end.timeIntervalSince(first.start)
        let width = [60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 86400].first { span / $0 <= Double(limit) } ?? 86400
        let groups = Dictionary(grouping: rows) { Int($0.start.timeIntervalSince(first.start) / width) }
        return groups.sorted { $0.key < $1.key }.map { _, rows in
            var sources: [String: UInt64] = [:]
            for row in rows { for source in row.sources { sources[source.name, default: 0] += source.writtenBytes } }
            return .init(start: rows.first!.start, end: rows.last!.end, awakeSeconds: rows.reduce(0) { $0 + $1.awakeSeconds },
                         writtenBytes: rows.reduce(0) { $0 + $1.writtenBytes }, swapBytes: rows.reduce(0) { $0 + $1.swapBytes },
                         sources: sources.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(4).map { .init(name: $0.key, writtenBytes: $0.value) },
                         slept: rows.contains(where: \.slept))
        }
    }

    private func level(_ bytes: UInt64, awake: Double, usual: Baseline?, event: ActivityEvent?) -> ActivityLevel {
        guard let usual, usual.median > 0 else { return .learning }
        if awake >= 6 * 3600 || Double(bytes) > usual.median { return usual.level(Double(bytes)) }
        if event != nil { return Double(bytes) >= usual.median * 0.75 ? .veryHigh : .high }
        // Compare shorter periods with the usual amount for the same awake time.
        let rates = days.filter { $0.day < readable.calendar.startOfDay(for: now) && $0.awakeSeconds >= 600 }
            .map { Double($0.writtenBytes) / $0.awakeSeconds }
        guard awake > 0, let median = ActivityBuilder.median(rates), median > 0 else { return .learning }
        let ratio = Double(bytes) / awake / median
        return ratio >= 4 && bytes >= ActivityBuilder.hotBytes ? .high : ratio < 0.3 ? .quiet : .typical
    }

    private func headline(_ bytes: UInt64, awake: Double, hasData: Bool, event: ActivityEvent?, similar: [ActivityEvent]) -> String {
        guard hasData else { return "Nothing was measured in this period" }
        let amount = "\(Readable.bytes(bytes)) in \(Readable.duration(awake))"
        guard let event else { return amount + " of awake time" }
        let largest = events.allSatisfy { $0.writtenBytes <= event.writtenBytes } && events.count > 2
        return (awake <= 1200 ? "A short burst: " : "A busy stretch: ") + amount
            + (largest ? ", the largest on record" : similar.count >= 3 ? ", like others before it" : "")
    }

    private func summary(_ rows: [Investigation.Contributor], swap: UInt64, measured: UInt64, matched: Bool,
                         unexplained: UInt64?, hasData: Bool) -> String {
        guard hasData else { return "The watcher was off, or the Mac was asleep or shut down." }
        guard measured > 0 else { return "The SSD was idle." }
        let total = Double(measured)
        // Swapping competes on size with the apps, so the sentence always names the real leader.
        var known = rows.filter { $0.kind != .kernel }.map { (name: $0.name, bytes: $0.writtenBytes) }
        if swap > 0 { known.append(("memory swapping", swap)) }
        let parts = known.sorted { $0.bytes > $1.bytes }.prefix(3).filter { !matched || Double($0.bytes) >= 0.05 * total }.map(\.name)
        var text = parts.isEmpty ? "No single app stood out." : "Mostly \(Readable.list(parts))."
        if parts.isEmpty, rows.isEmpty { text = "No app activity was saved for it." }
        else if let unexplained, Double(unexplained) >= 0.4 * total {
            text = (parts.isEmpty ? "" : parts.count == 1 ? "\(parts[0].prefix(1).uppercased() + parts[0].dropFirst()) was the largest known contributor. "
                : "The largest known contributors were \(Readable.list(parts)). ")
                + "\(Readable.percent(Double(unexplained) / total)) of the writes could not be matched to an app."
        }
        return text
    }

    /// Busy periods that keep starting around the same time of day.
    private func habit(_ event: ActivityEvent) -> String? {
        let calendar = readable.calendar
        func minutes(_ date: Date) -> Int { calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date) }
        let target = minutes(event.start)
        let near = events.filter {
            let distance = abs(minutes($0.start) - target)
            return min(distance, 1440 - distance) <= 60
        }
        let count = Set(near.map { calendar.startOfDay(for: $0.start) }).count
        let recorded = days.count
        guard count >= 4, recorded >= 5, Double(count) / Double(recorded) >= 0.4 else { return nil }
        return "Busy periods started around \(readable.time(event.start)) on \(count) of \(recorded) recorded days."
    }

    private func nextSteps(_ rows: [Investigation.Contributor], event: ActivityEvent?, similar: [ActivityEvent], swap: UInt64,
                           measured: UInt64, explainedShare: Double?, complete: Bool, hasData: Bool) -> [String] {
        var steps: [String] = []
        let health = health()
        if health.level == .attention { steps.append("Back up this Mac first, because the SSD reports a problem.") }
        guard hasData else { return steps + ["Check that monitoring is on, then look again after the next busy period."] }
        let whole = Double(max(measured, 1))
        if Double(swap) >= 0.25 * whole, swap >= 500_000_000 {
            steps.append("Quit apps or browser tabs you are not using when this happens. Activity Monitor shows which ones hold the most memory.")
        }
        let repeats = rows.prefix(3).filter { $0.kind == .app && $0.busyPeriods >= 3 && Double($0.writtenBytes) >= 0.1 * whole }
        if let app = repeats.first {
            steps.append("\(app.name) was one of the top two known writers in \(app.busyPeriods) of \(events.count) busy periods. "
                + (app.category == .browser ? "Fewer open tabs, fewer extensions or a smaller cache can reduce it."
                    : "Look for sync, indexing, cache or log settings in that app if you want to reduce it."))
        }
        if rows.prefix(5).contains(where: { $0.category == .updates && Double($0.writtenBytes) >= 0.1 * whole }) {
            steps.append("Updates and installs are one-off work, so nothing needs changing for them.")
        }
        if let explainedShare, explainedShare < 0.6, !complete, measured >= 1_000_000_000 {
            steps.append("The unmatched part cannot be recovered now. If this happens again, this version records which system services were involved.")
        }
        if event != nil, health.level == .good {
            steps.append(similar.isEmpty || steps.isEmpty
                ? "No action is needed for one burst of this size. The SSD is healthy" + (health.percentageUsed.map { " and has used \($0)% of its rated life." } ?? ".")
                : "This is not urgent. The SSD is healthy" + (health.percentageUsed.map { " and has used \($0)% of its rated life." } ?? "."))
        } else if steps.isEmpty { steps.append("Nothing here needs action.") }
        return steps
    }
}
