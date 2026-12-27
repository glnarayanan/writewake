import Foundation

/// One measured stretch of SSD activity. Totals come from the SSD's own counter where possible.
struct Slice {
    let start: Date
    let end: Date
    /// Nil when the Mac restarted inside the stretch, so awake time is unknown.
    let awake: Double?
    var bytes: UInt64
    var swap: UInt64?
    let slept: Bool
    /// The next reading came later than planned. Hourly summaries of old readings are not gaps.
    var gap = true

    /// Longer than two missed polls while awake, or across a restart: timing inside is unknown.
    var unmonitored: Bool { awake.map { gap && $0 > 900 } ?? true }
    /// True when all of the writes certainly happened after `date`.
    func dated(from date: Date) -> Bool { anchor >= date && (!unmonitored || start >= date) }
    /// Writes in a stretch that includes sleep happened while awake, normally after the wake.
    var activeStart: Date { slept && !unmonitored ? max(start, end.addingTimeInterval(-(awake ?? 0))) : start }
    var anchor: Date {
        let from = slept || awake == nil ? max(start, end.addingTimeInterval(-min(awake ?? 0, 600))) : start
        return from.addingTimeInterval(end.timeIntervalSince(from) / 2)
    }
    var bytesPerHour: Double? { awake.flatMap { $0 >= 10 ? Double(bytes) / $0 * 3600 : nil } }
}

public enum ActivityLevel: String, Codable, Sendable {
    case learning, quiet, typical, high, veryHigh = "very-high"
}

public struct DayUsage: Codable, Sendable, Identifiable {
    public var id: Date { day }
    /// Local midnight at the start of the day.
    public let day: Date
    public var writtenBytes: UInt64 = 0
    public var swapBytes: UInt64 = 0
    public var awakeSeconds: Double = 0
    /// False when the watcher was off or the Mac restarted for part of the day.
    public var complete = true

    public init(day: Date) { self.day = day }
}

/// A period of heavy writing. Overlapping rule hits belong to one event.
public struct ActivityEvent: Codable, Sendable, Identifiable, Equatable {
    /// Local month, day and start time, such as 1224-1405.
    public let id: String
    public let start: Date
    public let end: Date
    public let awakeSeconds: Double
    public let writtenBytes: UInt64
    public let swapBytes: UInt64
    public let peakBytesPerHour: Double?
    public let afterWake: Bool
    public let ongoing: Bool
    public let topSources: [String]
    /// Detection rules that fired during the event.
    public let alerts: Int
}

enum ActivityBuilder {
    static let hotBytesPerHour = 20e9
    static let hotBytes: UInt64 = 250_000_000
    static let eventBytes: UInt64 = 2_000_000_000
    static let mergeSeconds = 900.0

    static func slices(_ samples: [StorageSample], windows: [NativeWindow]) -> [Slice] {
        let devices = Dictionary(grouping: samples) { $0.machine + $0.device }
        // The drive seen most recently leads. Writes to other internal drives join its stretches.
        let ordered = devices.values.sorted { ($0.last?.time ?? .distantPast) > ($1.last?.time ?? .distantPast) }
        var result: [Slice] = []
        for rows in ordered {
            let previousDrives = result.indices
            var chain = SMARTWriteChain()
            for row in rows {
                guard let interval = chain.observe(row), interval.end > interval.start,
                      let bytes = interval.writeBytes.flatMap(UInt64.init) else { continue }
                let slice = Slice(start: interval.start, end: interval.end, awake: interval.awakeSeconds, bytes: bytes,
                                  swap: interval.swapOutPages.map { $0 * (row.system?.pageSize ?? 16_384) },
                                  slept: interval.flags.contains("sleep gap"),
                                  gap: interval.flags.contains("sampling gap or unknown elapsed time"))
                // Concurrent drives share one system swap counter. A new drive may have
                // no usable interval at all, or only cover part of the retained history.
                if let match = previousDrives.first(where: { result[$0].start <= slice.anchor && slice.anchor < result[$0].end })
                    ?? previousDrives.first(where: { result[$0].start < slice.end && slice.start < result[$0].end }) {
                    result[match].bytes += bytes
                } else {
                    result.append(slice)
                }
            }
        }
        result.sort { $0.start < $1.start }
        // The driver counter covers what the SSD counter has not yet, or cannot without smartctl.
        var extra: [Slice] = []
        var cursor = 0
        for window in windows.sorted(by: { $0.start < $1.start }) {
            guard let activity = window.activity else { continue }
            var open: Slice?
            func close() { if let slice = open { extra.append(slice) }; open = nil }
            for index in activity.ends.indices {
                let end = window.start.addingTimeInterval(activity.ends[index])
                let start = index == 0 ? window.start : window.start.addingTimeInterval(activity.ends[index - 1])
                guard end > start else { close(); continue }
                let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
                while cursor < result.count, result[cursor].end < middle { cursor += 1 }
                guard cursor == result.count || result[cursor].start > middle, let kilobytes = activity.ssd[index] else {
                    close(); continue
                }
                let awake = activity.awake[index], slept = end.timeIntervalSince(start) - awake > 2
                if let current = open, !slept, end.timeIntervalSince(current.start) <= 300 {
                    open = Slice(start: current.start, end: end, awake: (current.awake ?? 0) + awake,
                                 bytes: current.bytes + kilobytes * 1000,
                                 swap: (current.swap ?? 0) + (activity.swap[index] ?? 0) * 1000, slept: current.slept)
                } else {
                    close()
                    open = Slice(start: start, end: end, awake: awake, bytes: kilobytes * 1000,
                                 swap: activity.swap[index].map { $0 * 1000 }, slept: slept)
                }
            }
            close()
        }
        return extra.isEmpty ? result : (result + extra).sorted { $0.start < $1.start }
    }

    static func days(_ slices: [Slice], calendar: Calendar) -> [DayUsage] {
        var days: [Date: DayUsage] = [:]
        for slice in slices {
            let first = calendar.startOfDay(for: slice.start), last = calendar.startOfDay(for: slice.end)
            // Nobody knows which of these days the writes belong to.
            if slice.unmonitored, first != last {
                for day in [first, last] { days[day, default: DayUsage(day: day)].complete = false }
                continue
            }
            let day = calendar.startOfDay(for: slice.anchor)
            var usage = days[day] ?? DayUsage(day: day)
            usage.writtenBytes += slice.bytes
            usage.swapBytes += slice.swap ?? 0
            usage.awakeSeconds += slice.awake ?? 0
            if slice.unmonitored { usage.complete = false }
            days[day] = usage
        }
        return days.values.filter { $0.awakeSeconds > 0 || $0.writtenBytes > 0 }.sorted { $0.day < $1.day }
    }

    /// Runs of busy slices, joined across short pauses.
    static func runs(_ slices: [Slice]) -> [ArraySlice<Slice>] {
        func hot(_ slice: Slice) -> Bool {
            guard !slice.unmonitored, let rate = slice.bytesPerHour, rate >= hotBytesPerHour else { return false }
            // Seconds of awake time make any rate look high, so ask for real volume.
            return slice.bytes >= ((slice.awake ?? 0) < 120 ? 1_000_000_000 : hotBytes)
        }
        var ranges: [ClosedRange<Int>] = []
        for index in slices.indices where hot(slices[index]) {
            if let last = ranges.last,
               slices[index].activeStart.timeIntervalSince(slices[last.upperBound].end) <= mergeSeconds {
                ranges[ranges.count - 1] = last.lowerBound...index
            } else { ranges.append(index...index) }
        }
        return ranges.map { slices[$0] }.filter { $0.reduce(0) { $0 + $1.bytes } >= eventBytes }
    }

    static func median(_ values: [Double]) -> Double? { quantile(values, 0.5) }

    static func quantile(_ values: [Double], _ q: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let position = q * Double(sorted.count - 1)
        let low = Int(position)
        let high = min(low + 1, sorted.count - 1)
        return sorted[low] + (sorted[high] - sorted[low]) * (position - Double(low))
    }
}
