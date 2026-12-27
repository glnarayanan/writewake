import Foundation

/// What happened in one period, with the evidence behind each statement.
public struct Investigation: Codable, Sendable {
    public enum Confidence: String, Codable, Sendable { case high, medium, low }

    /// Show the unmatched share only when it reaches two percent of measured writes.
    public static func unmatchedShare(missing: UInt64, total: UInt64) -> Double? {
        guard total > 0, Double(missing) >= 0.02 * Double(total) else { return nil }
        return Double(missing) / Double(total)
    }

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

        // Preserve overages that averaging or the four-source display limit would hide.
        private let containsOverage: Bool?
        public var exceedsSSD: Bool {
            containsOverage == true || sources.reduce(UInt128(swapBytes)) { $0 + UInt128($1.writtenBytes) } > writtenBytes
        }

        init(start: Date, end: Date, awakeSeconds: Double, writtenBytes: UInt64, swapBytes: UInt64, sources: [Named],
             slept: Bool, containsOverage: Bool = false) {
            self.containsOverage = containsOverage ? true : nil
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
    /// Invalid durations or unrepresentable block indices return an empty timeline.
    public func blocks(of seconds: TimeInterval, calendar: Calendar = .current) -> [Point] {
        guard seconds > 0, seconds.isFinite else { return [] }
        let origin = calendar.startOfDay(for: start)
        var grouped: [Int: [Point]] = [:]
        for point in timeline {
            let middle = (point.start.timeIntervalSince(origin) + point.end.timeIntervalSince(origin)) / 2
            guard let index = Int(exactly: (middle / seconds).rounded(.down)) else { return [] }
            grouped[index, default: []].append(point)
        }
        return grouped.sorted { $0.key < $1.key }.map { key, points in
            var sources: [String: UInt64] = [:]
            for source in points.flatMap(\.sources) { sources[source.name, default: 0] += source.writtenBytes }
            let first = origin.addingTimeInterval(Double(key) * seconds)
            return Point(start: first, end: first.addingTimeInterval(seconds), awakeSeconds: points.reduce(0) { $0 + $1.awakeSeconds },
                         writtenBytes: points.reduce(0) { $0 + $1.writtenBytes }, swapBytes: points.reduce(0) { $0 + $1.swapBytes },
                         sources: sources.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { Named(name: $0.key, writtenBytes: $0.value) },
                         slept: points.contains(where: \.slept), containsOverage: points.contains(where: \.exceedsSSD))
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
        /// Nil when swapping was not recorded.
        let swap: UInt64?
        let rows: [SourceRow]
        let attributed: Bool
        let slept: Bool
        var middle: Date { start.addingTimeInterval(end.timeIntervalSince(start) / 2) }
    }

    /// Short measurements inside a period: the stored timeline, or for older versions the
    /// frames kept with nearby rule hits.
    private func points(from: Date, to: Date) throws -> (rows: [Point], detailed: Double) {
        var result: [Point] = []
        var covered: [ClosedRange<Date>] = []
        for window in windows where window.end > from && window.start < to {
            guard let activity = window.activity else { continue }
            covered.append(window.start...window.end)
            for index in activity.ends.indices {
                let start = index == 0 ? window.start : window.start.addingTimeInterval(activity.ends[index - 1])
                let end = window.start.addingTimeInterval(activity.ends[index])
                let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
                guard end > start, middle >= from, middle <= to, let kilobytes = activity.ssd[index] else { continue }
                result.append(Point(start: start, end: end, awake: activity.awake[index], bytes: kilobytes * 1000,
                                    swap: activity.swap[index].map { $0 * 1000 },
                                    rows: activity.sources.compactMap { source in
                                        source.series[index] == 0 ? nil : Self.row(source.name, kind: source.kind,
                                            bundle: source.bundle, bytes: source.series[index] * 1000)
                                    }, attributed: activity.attributedBytes != nil && activity.missingAttribution?.contains(index) != true,
                                    slept: end.timeIntervalSince(start) - activity.awake[index] > 2))
            }
        }
        let detailed = result.reduce(0) { $0 + $1.awake }
        var seen: Set<Int> = []
        let anomalies = try history.anomalies(from: from, to: to.addingTimeInterval(1500))
        let frames = try anomalies.flatMap { $0.preceding + ($0.triggeringWindow ?? []) + [$0.triggering] }
            + history.followups(from: from, to: to.addingTimeInterval(60))
        for frame in frames {
            guard let start = frame.intervalStart, start < frame.time, frame.mostlyInside(from, to),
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
                                bytes: written.reduce(0, +), swap: frame.swapOutPages.map { $0 * UInt64(getpagesize()) },
                                rows: Self.merge(sources), attributed: frame.attributedWriteBytes != nil, slept: frame.sleepGap == true))
        }
        return (result.sorted { $0.start < $1.start }, detailed)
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
        // A stretch without monitoring that lies mostly elsewhere says little about this period.
        let elsewhere = event != nil ? [] : slices.filter {
            $0.unmonitored && $0.end > from && $0.start < to && ($0.start < from || $0.end > to)
                && min($0.end, to).timeIntervalSince(max($0.start, from)) < 0.5 * $0.end.timeIntervalSince($0.start)
        }
        let eligible = slices.filter { slice in
            slice.end > from && slice.start < to && (!slice.unmonitored || (event == nil
                && !elsewhere.contains { $0.start == slice.start && $0.end == slice.end }))
        }
        let inside = eligible.filter { $0.anchor >= from && $0.anchor <= to }
        // A short period can fall inside one longer stretch.
        let touching = inside.isEmpty ? eligible : inside
        var (points, detailed) = try points(from: from, to: to)
        let sliceAwake = touching.reduce(0) { $0 + ($1.awake ?? 0) }
        // A period can start or end partway through a reading.
        let needed = touching.reduce(0) { total, slice in
            total + min(slice.awake ?? 0, max(0, min(slice.end, to).timeIntervalSince(max(slice.start, from))))
        }
        // Short measurements win when they cover the period. Otherwise the SSD counter does.
        let precise = points.reduce(0) { $0 + $1.awake }
        let fine = precise > 0 && precise >= 0.9 * needed && !touching.contains(where: \.unmonitored)
        let useSlices = !fine && !touching.isEmpty
        // Whole readings can reach past the period. App detail must then cover the same minutes as the total.
        var evidence = (from: from, to: to)
        let latest = touching.lazy.map(\.end).max()
        if event == nil, useSlices, let first = touching.first?.start, let last = latest, first < last {
            evidence = (first, last)
            (points, detailed) = try self.points(from: first, to: last)
        }
        let pointAwake = points.reduce(0) { $0 + $1.awake }
        let awake = useSlices ? sliceAwake : pointAwake
        let measured = useSlices ? touching.reduce(0) { $0 + $1.bytes } : points.reduce(0) { $0 + $1.bytes }
        // App detail from the stored timeline, rather than from frames beside a rule hit.
        let detailedTiming = detailed > 0 && detailed >= 0.8 * awake
        let complete = detailedTiming && points.allSatisfy(\.attributed)
        let swaps = useSlices ? touching.map(\.swap) : points.map(\.swap)
        let swapKnown = swaps.contains { $0 != nil }, swapComplete = swapKnown && !swaps.contains { $0 == nil }
        let swap = min(measured, swaps.reduce(0) { $0 + ($1 ?? 0) })
        // A coarse total can reach well past the edges. Then name the period it really covers.
        var wider: ClosedRange<Date>?
        if event == nil, useSlices, let first = touching.first?.activeStart, let last = latest,
           max(0, from.timeIntervalSince(first)) + max(0, last.timeIntervalSince(to)) > 0.1 * to.timeIntervalSince(from) {
            wider = first...max(first, last)
        }
        let start = event?.start ?? wider?.lowerBound ?? max(from, (useSlices ? touching.first?.start : points.first?.start) ?? from)
        let end = wider?.upperBound ?? min(to, (useSlices ? latest : points.last?.end) ?? to)
        // Nothing measured is different from nothing written.
        let hasData = !touching.isEmpty || !points.isEmpty

        // Who wrote. Frames beside the event are precise. Whole batches are the older fallback.
        let batches = usage(from: evidence.from, to: evidence.to)
        let framesCover = pointAwake >= 0.7 * max(awake, 1)
        var rows: [SourceRow]
        var span: ClosedRange<Date>?
        if detailedTiming || !framesCover {
            rows = batches.rows
            span = batches.span
        } else {
            rows = Self.merge(points.flatMap(\.rows))
            span = points.first.map { $0.start...points.map(\.end).max()! }
        }
        rows = Self.separatingSwap(rows, swap: swap)
        let matched = span.map { $0.upperBound.timeIntervalSince($0.lowerBound) <= 1.5 * max(evidence.to.timeIntervalSince(evidence.from), 1) + 60 } ?? false
        let named = rows.reduce(0) { $0 + $1.bytes }
        // Then nobody can say how much of each app's total went to this SSD.
        let spills = matched && hasData && Self.exceeds(named + swap, measured: measured)
        let explained = matched && hasData && !spills ? min(measured, named + swap) : nil
        let unexplained = explained.map { measured - $0 }
        let explainedShare = explained.map { measured == 0 ? 1 : Double($0) / Double(measured) }
        let confidence: Investigation.Confidence = explainedShare.map { $0 >= 0.8 ? .high : $0 >= 0.5 ? .medium : .low } ?? .low

        let firstDay = readable.calendar.startOfDay(for: from)
        let past = sourceHistory { $0.end < from }
        let otherDays = sourceHistory { $0.end < firstDay || readable.calendar.startOfDay(for: $0.end) > to }
        let historyDays = recordedSince.map { from.timeIntervalSince($0) / 86400 } ?? 0
        let detailedDays = detailedSince.map { from.timeIntervalSince($0) / 86400 } ?? 0
        let leaders = events.map { $0.topSources.prefix(2) }
        let contributors = rows.prefix(12).map { row in
            Investigation.Contributor(
                name: row.title, kind: row.kind, category: row.category, note: row.note, bundle: row.bundle,
                writtenBytes: row.bytes,
                share: matched && !spills && measured > 0 ? min(1, Double(row.bytes) / Double(measured)) : nil,
                typicalDayBytes: otherDays[row.title]?.typical(),
                busyPeriods: leaders.count { $0.contains(row.title) },
                // Older versions never saw system services, so only apps can be new.
                firstSeenHere: row.kind == .app && past[row.title] == nil && historyDays >= 3)
        }

        let exact = timeline(points: points, slices: useSlices ? touching : [])
        let timeline = Self.bucketed(exact, limit: 120)
        // A display bucket may also contain untimed bytes from a different drive.
        let peak = exact.filter { $0.awakeSeconds >= 10 }.max {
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
            if let peak, timeline.count > 1, measured > 100_000_000, peak.awakeSeconds <= 0.5 * awake {
                add(.size, "Writing was fastest at \(readable.time(peak.start)), with \(Readable.bytes(peak.writtenBytes)) in \(Readable.duration(peak.awakeSeconds)).")
            }
            let top = contributors.filter { $0.kind != .kernel }.prefix(3)
            if let first = top.first {
                if spills {
                    add(.contributors, "\(first.name) wrote the most: \(Readable.bytes(first.writtenBytes)), counting every disk.")
                } else if matched, measured > 0 {
                    add(.contributors, "\(first.name) wrote the most among recorded apps: \(Readable.bytes(first.writtenBytes)), \(share(first.writtenBytes)) of the total.")
                } else if !matched, let span {
                    add(.contributors, "App activity was only saved for \(readable.range(span.lowerBound, span.upperBound, now: now)), a longer span than this period. \(first.name) led with \(Readable.bytes(first.writtenBytes)).", "measured", .medium)
                }
            }
            if swapKnown, measured > 0 {
                let part = Double(swap) / Double(whole)
                let moved = "macOS moved \(Readable.bytes(swap)) of memory to the SSD (\(share(swap)) of the total)"
                if part >= 0.25, swap >= 500_000_000 {
                    add(.memory, moved + ". That was one of the main sources.")
                    add(.memory, "The Mac was short of memory for what was open.", "inferred", .medium)
                } else if part >= 0.05, swap >= 100_000_000 {
                    add(.memory, moved + ", a \(part >= 0.15 ? "noticeable" : "small") part.")
                } else if !swapComplete {
                    add(.memory, "Memory swapping was not recorded for all of this period.")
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
                    add(topic, "\(text) and wrote \(Readable.bytes(bytes))" + (spills ? "." : " (\(share(bytes)))."))
                }
            }
            let new = contributors.prefix(8).filter { $0.firstSeenHere && $0.writtenBytes >= 20_000_000 }.map(\.name)
            if !new.isEmpty {
                add(.newApp, "\(Readable.list(new)) had not appeared among this Mac's recorded writers before. A first launch, update or import can write more than usual.", "inferred", .medium)
            }
            if let event {
                if similar.isEmpty {
                    if detailedDays >= 3 {
                        add(.pattern, "Nothing of this size was recorded in the \(Int(detailedDays.rounded())) days before it.")
                    }
                } else {
                    let last = readable.range(similar.last!.start, similar.last!.end, now: now), span = Int(historyDays.rounded())
                    let days = Set(similar.map { readable.calendar.startOfDay(for: $0.start) }).count
                    add(.pattern, similar.count == 1
                        ? "Something at least half this size happened once in the \(span) days before: \(last)."
                        : "Something at least half this size happened \(similar.count == 2 ? "twice" : "\(similar.count) times")\(days == similar.count ? "" : " on \(days) day\(days == 1 ? "" : "s")") in the \(span) days before. The latest was \(last).")
                }
                if let habit = habit(event) { add(.pattern, habit, "inferred", .medium) }
            }
        }

        var notes: [String] = []
        if let wider { notes.append("Only a total for \(readable.range(wider.lowerBound, wider.upperBound, now: now)) was recorded, so this covers more than you asked for.") }
        if !hasData { notes.append("No measurements were saved for this period.") }
        if spills {
            notes.append("Apps wrote \(Readable.bytes(named)) in total, more than this SSD recorded. macOS counts an app's writes to every disk, so some probably went to an external disk or a disk image.")
        }
        let loose = elsewhere.reduce(0) { $0 + $1.bytes }
        if loose >= 100_000_000, let first = elsewhere.first?.start, let last = elsewhere.map(\.end).max() {
            notes.append("Another \(Readable.bytes(loose)) was written between \(readable.range(first, last, now: now)) while monitoring was off. It is not counted here, because its time is unknown.")
        }
        if let unexplained, let explainedShare, explainedShare < 0.9, unexplained >= 100_000_000 {
            add(.gap, "\(Readable.bytes(unexplained)) (\(share(unexplained))) cannot be matched to an app.", "measured", .high)
            notes.append(complete ? "macOS did not say who made the unmatched writes."
                : detailed > 0 && !points.contains(where: \.attributed) ? "App activity was unavailable for this period."
                : detailed > 0 ? "App detail was only saved for part of this period, so the rest cannot be matched."
                : rows.isEmpty ? "No app activity was saved to match them with."
                : "This period was recorded by a version that could not see system services or programs that had already quit. The unmatched part may belong to them, but it cannot be recovered.")
        }
        if rows.isEmpty, hasData, unexplained == nil { notes.append("No app activity was saved for this period.") }
        if touching.contains(where: \.slept) {
            notes.append("The Mac slept during part of this period. Writes are counted, but their exact minute is not known.")
        }
        if touching.contains(where: { $0.unmonitored && $0.awake != nil }) {
            notes.append("Monitoring was off or not reading for part of this period.")
        }
        if to.timeIntervalSince(now) > -1200, monitor.state == .running {
            notes.append("Readings are saved every 15 minutes, or within a few minutes of a burst, so the latest activity can still be missing.")
        }

        // At least half of the awake time is known this finely.
        var passed = 0.0
        let half = exact.reduce(0) { $0 + $1.awakeSeconds } / 2
        let resolution = exact.map(\.awakeSeconds).sorted().first { passed += $0; return passed >= half } ?? 0
        let wall = max(1, to.timeIntervalSince(from))
        // A gap on one drive can enclose a measured interval on another.
        var through = from, measuredWall = 0.0
        for slice in touching {
            measuredWall += max(0, min(slice.end, to).timeIntervalSince(max(slice.start, through)))
            through = max(through, slice.end)
        }
        return Investigation(
            eventID: event?.id, start: start, end: end, awakeSeconds: awake, writtenBytes: hasData ? measured : nil,
            peakBytesPerHour: peak.map { Double($0.writtenBytes) / $0.awakeSeconds * 3600 }, peakTime: peak?.start,
            level: level,
            headline: headline(measured, awake: awake, hasData: hasData, event: event, similar: similar),
            summary: summary(contributors, swap: swap, measured: measured, matched: matched, spills: spills, unexplained: unexplained, hasData: hasData),
            contributors: contributors, swapBytes: swapKnown ? swap : nil,
            swapShare: swapKnown && measured > 0 ? Double(swap) / Double(measured) : nil,
            explainedBytes: explained, unexplainedBytes: unexplained, usualDayBytes: usual.map { UInt64($0.median) },
            attributionConfidence: confidence, timeline: timeline, findings: findings,
            similar: Array(similar.suffix(8).reversed()),
            nextSteps: nextSteps(contributors, event: event, similar: similar, swap: swap, measured: measured,
                                 explainedShare: explainedShare, complete: complete, detailed: detailed, hasData: hasData),
            coverage: .init(measuredShare: min(1, max(measuredWall / wall, fine ? pointAwake / wall : 0)),
                            resolutionSeconds: resolution, completeAttribution: complete,
                            contributorStart: span?.lowerBound, contributorEnd: span?.upperBound, notes: notes),
            alerts: marks.filter { $0.time > start && $0.time <= end.addingTimeInterval(60) }.map(\.id))
    }

    /// Fine points where they exist, and the measured stretch for the time they leave out.
    private func timeline(points: [Point], slices: [Slice]) -> [Investigation.Point] {
        func output(_ point: Point, bytes: UInt64) -> Investigation.Point {
            let rows = Self.separatingSwap(point.rows, swap: point.swap ?? 0)
            let named = rows.reduce(UInt128(point.swap ?? 0)) { $0 + UInt128($1.bytes) }
            // When SMART rounding alone puts the writers over budget, reduce their chart
            // shares proportionally. Carry fractional bytes to keep the stack exact.
            var remainder: UInt128 = 0
            func portion(_ amount: UInt64) -> UInt64 {
                guard named > bytes, named <= point.bytes else { return amount }
                let product = UInt128(amount) * UInt128(bytes) + remainder
                remainder = product % named
                return UInt64(product / named)
            }
            return .init(start: point.slept ? max(point.start, point.end.addingTimeInterval(-point.awake)) : point.start, end: point.end,
                         awakeSeconds: point.awake, writtenBytes: bytes, swapBytes: portion(point.swap ?? 0),
                         sources: rows.prefix(4).map { .init(name: $0.title, writtenBytes: portion($0.bytes)) },
                         slept: point.slept, containsOverage: named > point.bytes)
        }
        guard !slices.isEmpty else { return points.map { output($0, bytes: $0.bytes) } }
        var result: [Investigation.Point] = []
        for slice in slices {
            let inside = slice.unmonitored ? [] : points.filter { $0.middle >= slice.start && $0.middle < slice.end }
            // SMART counts 512 KB units and each driver point drops sub-kB bytes.
            // Require agreement to 1% too, so a single unit cannot inflate a small peak.
            let total = inside.reduce(UInt64(0)) { $0 + $1.bytes }
            let difference = max(total, slice.bytes) - min(total, slice.bytes)
            if !inside.isEmpty, slice.awake.map({ inside.reduce(0) { $0 + $1.awake } >= 0.8 * $0 }) == true,
               difference <= min(total, slice.bytes) / 100, difference <= 512_000 + UInt64(inside.count) * 999 {
                var cumulative: UInt64 = 0, assigned: UInt64 = 0
                for point in inside {
                    cumulative += point.bytes
                    let boundary = total == slice.bytes ? cumulative : UInt64(UInt128(cumulative) * UInt128(slice.bytes) / UInt128(total))
                    result.append(output(point, bytes: boundary - assigned))
                    assigned = boundary
                }
            } else {
                result.append(.init(start: slice.activeStart, end: slice.end, awakeSeconds: slice.unmonitored ? 0 : (slice.awake ?? 0), writtenBytes: slice.bytes,
                                    swapBytes: slice.swap ?? 0, sources: [], slept: slice.slept))
            }
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func bucketed(_ rows: [Investigation.Point], limit: Int) -> [Investigation.Point] {
        guard rows.count > limit, let first = rows.first, let last = rows.lazy.map(\.end).max() else { return rows }
        let span = last.timeIntervalSince(first.start)
        let width = [60, 120, 300, 600, 900, 1800, 3600, 7200, 14400, 86400].first { span / $0 <= Double(limit) } ?? 86400
        let groups = Dictionary(grouping: rows) { Int($0.start.timeIntervalSince(first.start) / width) }
        return groups.sorted { $0.key < $1.key }.map { _, rows in
            var sources: [String: UInt64] = [:]
            for row in rows { for source in row.sources { sources[source.name, default: 0] += source.writtenBytes } }
            return .init(start: rows.first!.start, end: rows.lazy.map(\.end).max()!, awakeSeconds: rows.reduce(0) { $0 + $1.awakeSeconds },
                         writtenBytes: rows.reduce(0) { $0 + $1.writtenBytes }, swapBytes: rows.reduce(0) { $0 + $1.swapBytes },
                         sources: sources.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(4).map { .init(name: $0.key, writtenBytes: $0.value) },
                         slept: rows.contains(where: \.slept), containsOverage: rows.contains(where: \.exceedsSSD))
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
        let largest = events.allSatisfy { $0.writtenBytes <= event.writtenBytes } && events.count > 2 && detailedSince == recordedSince
        return (awake <= 1200 ? "A short burst: " : "A busy stretch: ") + amount
            + (largest ? ", the largest on record" : similar.count >= 3 ? ", like others before it" : "")
    }

    private func summary(_ rows: [Investigation.Contributor], swap: UInt64, measured: UInt64, matched: Bool, spills: Bool,
                         unexplained: UInt64?, hasData: Bool) -> String {
        guard hasData else { return "The watcher was off, or the Mac was asleep or shut down." }
        guard measured > 0 else { return "The SSD was idle." }
        let total = Double(measured)
        // Swapping competes on size with the apps, so the sentence always names the real leader.
        var known = rows.filter { $0.kind != .kernel }.map { (name: $0.name, bytes: $0.writtenBytes) }
        if swap > 0 { known.append(("memory swapping", swap)) }
        let parts = known.sorted { $0.bytes > $1.bytes }.prefix(3).filter { !matched || Double($0.bytes) >= 0.05 * total }.map(\.name)
        var text = parts.isEmpty ? "No single app stood out." : "Mostly \(Readable.list(parts))."
        if spills, parts.isEmpty { text = "The recorded activity includes writes to other disks." }
        else if spills { text = "\(Readable.list(parts)) wrote the most, but apps also wrote to other disks." }
        else if parts.isEmpty, rows.isEmpty { text = "No app activity was saved for it." }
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
                           measured: UInt64, explainedShare: Double?, complete: Bool, detailed: Double, hasData: Bool) -> [String] {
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
        // Only periods saved by an older version are certain to look better next time.
        if let explainedShare, explainedShare < 0.6, !complete, detailed == 0, measured >= 1_000_000_000 {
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
