import Darwin
import Foundation
import WritewakeCore

func monitoringSummary(_ state: URL) throws -> String {
    if FileManager.default.fileExists(atPath: state.appendingPathComponent(".pilot-state").path) {
        let pilot = try pilotStatus(PilotState(state.path))
        return "pilot \(pilot.status) • native \(pilot.nativeFreshness) • SMART \(pilot.smartFreshness)"
    }
    guard let history = try History.existing(in: state) else { return "no history" }
    let status = MonitorStatus.evaluate(latest: try history.overviewSamples(since: Date()).last { $0.source == "live" },
                                        lastWindowEnd: try history.latestNativeWindow()?.end,
                                        watching: MonitorStatus.isWatching(state))
    // The word "unverified" stays in this JSON string for scripts written against 0.1.
    return status.state == .running || status.state == .starting ? "on" : "unverified • " + status.state.rawValue
}

private struct RawOverview: Encodable {
    struct Device: Encodable {
        let machine: String
        let device: String
        let sampleTime: Date?
        let source: String?
        let freshness: String
        let quality: String
        let smart: SMART?
        let issue: String?
        let lifetimeHostWriteBytes: String?
        let observedHostWriteBytes: String?
        let qualifiedPeakBytesPerSecond: Double?
        let intervalCount: Int
        let qualifiedCount: Int
        let latestInterval: Interval?
        let firstAttempt: Date?
        let attempts: Int
        let missingWriteCounters: Int

        init(_ report: DeviceReport, recent: [StorageSample], now: Date) {
            firstAttempt = recent.first?.time
            attempts = recent.count
            missingWriteCounters = recent.filter { $0.smart?.counters["data_units_written"] == nil }.count
            machine = report.machine
            device = report.device
            let sample = report.latestLive ?? report.latestCheckpoint
            source = sample?.source
            sampleTime = sample?.time
            smart = sample?.smart
            issue = sample?.issue
            lifetimeHostWriteBytes = smart?.lifetimeWriteBytes
            if let live = report.latestLive {
                let age = now.timeIntervalSince(live.time)
                freshness = age < 0 ? "clock uncertain" : age >= (live.expectedInterval ?? 300) * 3 ? "stale" : "recent"
            } else {
                freshness = "checkpoint only"
            }
            if let smart {
                if smart.counters.isEmpty {
                    quality = "NVMe metrics unsupported or unavailable"
                } else if smart.exitStatus != 0 || !smart.warnings.isEmpty || lifetimeHostWriteBytes == nil || issue != nil {
                    quality = "partial"
                } else { quality = "available" }
            } else { quality = "unavailable" }
            observedHostWriteBytes = report.observedWriteBytes
            qualifiedPeakBytesPerSecond = report.qualifiedPeakBytesPerSecond
            intervalCount = report.intervals.count
            qualifiedCount = report.intervals.filter { $0.writeBytesPerSecond != nil }.count
            latestInterval = report.intervals.last
        }
    }

    let asOf: Date
    let since: Date
    let monitoring: String
    let devices: [Device]
    let recentAnomalies: [IncidentReference]
    let writers: ProcessReport?
    let lastNative: Date?
    let coverage: ProcessCoverage?

    init(state: URL, healthOnly: Bool) throws {
        asOf = Date()
        since = asOf.addingTimeInterval(-86400)
        guard let history = try History.existing(in: state) else {
            monitoring = "no history"
            devices = []
            recentAnomalies = []
            writers = nil
            lastNative = nil
            coverage = nil
            return
        }
        monitoring = try monitoringSummary(state)
        let samples = try history.overviewSamples(since: since)
        let now = asOf, start = since
        let live = Dictionary(grouping: samples.filter { $0.source == "live" && $0.time >= start }) {
            [$0.machine, $0.device]
        }
        devices = Reports.summarize(samples, since: since).map {
            Device($0, recent: live[[$0.machine, $0.device]] ?? [], now: now)
        }
        if healthOnly {
            recentAnomalies = []
            writers = nil
            lastNative = nil
            coverage = nil
            return
        }
        recentAnomalies = try history.recentAnomalies(since: since)
        let windows = try history.windows(since: now.addingTimeInterval(-3600), limit: 240)
        let latest = try history.latestNativeWindow()
        lastNative = latest?.end
        coverage = latest?.latestCoverage
        writers = windows.isEmpty ? nil : ProcessReport(windows: windows, grouping: .process)
    }

    func display(healthOnly: Bool) {
        Terminal.heading(healthOnly ? "writewake  •  Latest stored SSD health" : "writewake  •  Last 24 hours")
        Terminal.line("Monitoring  \(monitoring)")
        if devices.isEmpty {
            Terminal.line("No stored SSD samples here. Run writewake doctor, then writewake sample.")
            Terminal.line("For another history use writewake overview --state DIRECTORY.")
            if lastNative == nil && recentAnomalies.isEmpty { return }
        }
        for row in devices {
            print()
            Terminal.heading("\(row.smart?.model ?? "Unknown model")  •  \(row.device.prefix(12))  •  host \(row.machine.prefix(8))")
            if let date = row.sampleTime {
                Terminal.line("\(Terminal.timestamp(date))  •  \(row.freshness)  •  \(row.quality)")
            }
            let passed = row.smart?.passed.map { $0 ? "passed" : "failed" } ?? "unknown"
            let wear = row.smart?.counters["percentage_used"].map { $0 + "%" } ?? "unavailable"
            let temp = row.smart?.counters["temperature"].map { $0 + " °C" } ?? "unavailable"
            Terminal.line("SMART \(passed)    Percentage used \(wear)    Temperature \(temp)")
            Terminal.line("Lifetime host writes  \(Terminal.bytes(row.lifetimeHostWriteBytes))")
            if let issue = row.issue ?? row.smart?.warnings.first { Terminal.line("Notice  \(issue)") }
            if healthOnly {
                Terminal.line("Source  " + (row.source ?? "unknown"))
                continue
            }
            if row.source != "live" { Terminal.line("Imported checkpoint excluded from live totals."); continue }
            if let first = row.firstAttempt {
                Terminal.line("\(row.attempts) collection attempts since \(Terminal.timestamp(first))")
            } else {
                Terminal.line("No collection attempts in the last 24 hours.")
            }
            if row.missingWriteCounters > 0 {
                Terminal.line("Incomplete history  •  Missing write counters in \(row.missingWriteCounters) attempts")
            }
            Terminal.line("Observed host writes  \(Terminal.bytes(row.observedHostWriteBytes))")
            Terminal.line("Qualified peak  \(Terminal.rate(row.qualifiedPeakBytesPerSecond))    Rates available for \(row.qualifiedCount)/\(row.intervalCount) intervals")
            if let interval = row.latestInterval {
                Terminal.line("Last interval ending \(Terminal.timestamp(interval.end))  \(Terminal.rate(interval.writeBytesPerSecond))")
                if !interval.flags.isEmpty { Terminal.line(interval.flags.joined(separator: " • ")) }
            } else { Terminal.line("Need two comparable live samples for an interval.") }
        }
        if healthOnly { return }
        print()
        Terminal.heading("Recent anomalies  •  Last 24 hours")
        if recentAnomalies.isEmpty { Terminal.line("None recorded in this window.") }
        for event in recentAnomalies { Terminal.line("\(Terminal.timestamp(event.time))  \(event.disposition)") }
        print()
        Terminal.heading("Process writers  •  Batches ending in the last hour")
        if let lastNative, let coverage, lastNative >= asOf.addingTimeInterval(-3600) {
            Terminal.line("\(Terminal.timestamp(lastNative))  •  \(coverage.comparable)/\(coverage.listed) comparable processes")
        }
        if let writers, !writers.contributors.isEmpty {
            for writer in writers.contributors.prefix(5) {
                Terminal.line("\(Terminal.bytes(writer.writtenBytes))  \(writer.label)")
            }
            Terminal.line("Observed process totals are lower bounds across devices.")
        } else { Terminal.line("No recent contributor evidence available.") }
        print()
        Terminal.line("Explore  history --days 7  •  incidents  •  --help")
    }
}

func overview(_ state: URL, json: Bool, healthOnly: Bool = false, details: Bool = false) throws {
    if !json, !healthOnly, !details {
        guard let history = try History.existing(in: state) else {
            Terminal.heading("writewake")
            print()
            Terminal.line("There is no history yet. writewake learns by watching, so start the watcher once:")
            Terminal.line("  brew services start writewake")
            Terminal.line("Without Homebrew, run writewake watch and leave it open.")
            print()
            Terminal.line("The first numbers appear after about five minutes, and a comparison with your usual day after five days. Run writewake doctor to check this Mac.")
            return
        }
        let insights = try Insights(history, directory: state, readable: Terminal.readable)
        // Imported checkpoints alone have no activity to summarise.
        if insights.recordedSince != nil || insights.monitor.lastSaved != nil {
            overviewPage(insights, utc: Terminal.utc)
            return
        }
    }
    let result = try RawOverview(state: state, healthOnly: healthOnly)
    if json {
        if healthOnly { try emit(result.devices) } else { try emit(result) }
    } else { result.display(healthOnly: healthOnly) }
}
