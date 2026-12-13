import Foundation

public struct DeviceReport: Codable {
    public let machine: String
    public let device: String
    public let latestLive: StorageSample?
    public let latestSMART: StorageSample?
    public let latestCheckpoint: StorageSample?
    public let importedCheckpoints: Int
    public let observedWriteBytes: String?
    public let qualifiedPeakBytesPerSecond: Double?
    public let intervals: [Interval]
    public var activeDetectionSource: String? = nil
}

public enum Reports {
    public static func summarize(_ measurements: [StorageSample], since: Date? = nil) -> [DeviceReport] {
        struct Identity: Hashable { let machine: String; let device: String }
        let groups = Dictionary(grouping: measurements) { Identity(machine: $0.machine, device: $0.device) }
        return groups.map { identity, rows in
            let live = rows.filter { $0.source == "live" }
            // Keep partial health evidence visible independently of write accounting.
            let latestSMART = live.last { $0.smart?.counters.isEmpty == false }
            var chain = SMARTWriteChain()
            let lastWrite = live.lastIndex(where: \.hasWriteUnits) ?? -1
            var previous: StorageSample?
            var anchored = false
            let intervals = live.enumerated().compactMap { index, sample -> Interval? in
                let bridging = anchored && index <= lastWrite
                let writeInterval = chain.observe(sample)
                if sample.hasWriteUnits { anchored = true }
                // Keep read-only head/tail intervals outside a completed write bridge.
                guard sample.smart?.counters.isEmpty == false else { return nil }
                defer { previous = sample }
                guard let interval = writeInterval ?? (bridging ? nil : previous.flatMap { Interval($0, sample) })
                else { return nil }
                if let since, min(interval.start, interval.end) < since { return nil }
                return interval
            }
            var total: UInt128 = 0
            var observed = false
            var overflow = false
            for interval in intervals {
                guard let bytes = interval.writeBytes.flatMap(UInt128.init) else { continue }
                let sum = total.addingReportingOverflow(bytes)
                total = sum.partialValue
                overflow = overflow || sum.overflow
                observed = true
            }
            return DeviceReport(machine: identity.machine, device: identity.device, latestLive: live.last,
                                latestSMART: latestSMART, latestCheckpoint: rows.filter { $0.source != "live" }.max { $0.time < $1.time },
                                importedCheckpoints: rows.count - live.count,
                                observedWriteBytes: observed && !overflow ? String(total) : nil,
                                qualifiedPeakBytesPerSecond: intervals.compactMap(\.writeBytesPerSecond).max(),
                                intervals: intervals)
        }.sorted { ($0.machine, $0.device) < ($1.machine, $1.device) }
    }
}

public struct ProcessReport: Codable {
    public enum Grouping: String, Codable { case process, application, bundle, ownership }
    public struct Contributor: Codable {
        public let label: String
        public let readBytes: String
        public let writtenBytes: String
        public let observedWindows: Int
    }

    public let grouping: Grouping
    public let windows: Int
    public let contributors: [Contributor]

    public init(windows: [NativeWindow], grouping: Grouping) {
        self.grouping = grouping
        self.windows = windows.count
        struct Accumulator {
            let label: String
            var reads: UInt128 = 0
            var writes: UInt128 = 0
            var lastWindow = -1
            var count = 0
        }
        var groups: [String: Accumulator] = [:]
        for (windowIndex, window) in windows.enumerated() {
            for row in window.contributors {
                let key: String
                let label: String
                switch grouping {
                case .process:
                    key = "\(window.bootIdentity ?? "window-\(windowIndex)")/\(row.pid)/\(row.start)"
                    label = "\(row.name ?? "Process") (PID \(row.pid))"
                case .application:
                    label = row.application ?? "Unresolved application"
                    key = row.bundleIdentifier ?? label
                case .bundle:
                    label = row.bundleIdentifier ?? "Unresolved bundle"
                    key = label
                case .ownership:
                    label = row.ownership ?? "Unknown ownership"
                    key = label
                }
                var group = groups[key] ?? Accumulator(label: label)
                group.reads += UInt128(row.observedReadBytes) ?? 0
                group.writes += UInt128(row.observedWriteBytes) ?? 0
                if group.lastWindow != windowIndex {
                    group.count += 1
                    group.lastWindow = windowIndex
                }
                groups[key] = group
            }
        }
        contributors = groups.sorted {
            if $0.value.writes != $1.value.writes { return $0.value.writes > $1.value.writes }
            if $0.value.reads != $1.value.reads { return $0.value.reads > $1.value.reads }
            return $0.key < $1.key
        }.prefix(100).map { _, row in
            Contributor(label: row.label, readBytes: String(row.reads), writtenBytes: String(row.writes),
                        observedWindows: row.count)
        }
    }
}
