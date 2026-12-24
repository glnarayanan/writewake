import Darwin
import Foundation
import WritewakeCore


struct Arguments {
    var values: [String]
    mutating func flag(_ name: String) -> Bool {
        guard let index = values.firstIndex(of: name) else { return false }
        values.remove(at: index)
        return true
    }
    mutating func option(_ name: String) throws -> String? {
        guard let index = values.firstIndex(of: name) else { return nil }
        guard index + 1 < values.count, !values[index + 1].hasPrefix("--") else {
            throw WritewakeError("Missing value for " + name)
        }
        values.remove(at: index)
        return values.remove(at: index)
    }
    mutating func done() throws {
        guard values.isEmpty else { throw WritewakeError("Unexpected argument: " + values[0]) }
    }
}

func emit<T: Encodable>(_ value: T) throws {
    let data = try JSON.encoder().encode(value)
    print(String(decoding: data, as: UTF8.self))
    fflush(nil)
}

private func readBounded(_ path: String) throws -> Data {
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw WritewakeError("Cannot open import file") }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var info = stat()
    let limit = 32_000_000
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= limit else {
        throw WritewakeError("Import requires a regular file up to 32 MB")
    }
    let data = try file.read(upToCount: limit + 1) ?? Data()
    guard data.count <= limit else { throw WritewakeError("Import exceeded 32 MB") }
    return data
}

func measure(_ history: History, devices: [Device], provider: SmartctlProvider?,
                     system: SystemMetrics, expectedInterval: Double? = nil) -> [StorageSample] {
    var measurements: [StorageSample] = []
    let boot = NativeCollectors.bootIdentity()
    let groups = Dictionary(grouping: devices.filter(\.monitored), by: \.id)
    for (_, group) in groups.sorted(by: { ($0.key ?? "") < ($1.key ?? "") }) {
        guard group.count == 1, let device = group.first, let id = device.id else { continue }
        var time = Date()
        var continuous = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        var awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        var smart: SMART?
        var issue: String?
        if let provider {
            do {
                smart = try provider.read(device)
                if smart?.counters.isEmpty != false { issue = "NVMe counters unavailable; inspect SMART exit status" }
            } catch {
                issue = error.localizedDescription
            }
        } else {
            issue = "smartctl unavailable. Install smartmontools and add its bin directory to PATH."
        }
        // The Mac can sleep while smartctl runs. The counters then belong to the later moment.
        let after = (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW), clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
        if after.0 - continuous > after.1 - awake + 2_000_000_000 {
            (continuous, awake) = after
            time = Date()
        }
        measurements.append(StorageSample(machine: history.machine, device: id, time: time, source: "live",
                                        boot: boot, continuous: continuous, awake: awake, smart: smart,
                                        system: system, issue: issue, expectedInterval: expectedInterval))
    }
    return measurements
}

func collect(_ history: History, devices: [Device], provider: SmartctlProvider?, nativeWindow: NativeWindow? = nil,
                     expectedInterval: Double? = nil, system: SystemMetrics = NativeCollectors.system()) throws -> [StorageSample] {
    let measurements = measure(history, devices: devices, provider: provider, system: system, expectedInterval: expectedInterval)
    guard !measurements.isEmpty || nativeWindow != nil else {
        throw WritewakeError("No internal SSD with unambiguous hardware identity was discovered")
    }
    try history.append(measurements, nativeWindow: nativeWindow)
    return measurements
}

private func show(_ reports: [DeviceReport], status: Bool) {
    if reports.isEmpty { Terminal.line("No matching measurements") }
    for row in reports {
        Terminal.heading("Device \(row.device) on \(row.machine)")
        if let live = row.latestLive { Terminal.line("  Last collection: \(Terminal.timestamp(live.time))") }
        if let last = row.latestSMART, let smart = last.smart {
            Terminal.line("  Last SMART counters: \(Terminal.timestamp(last.time))")
            Terminal.line("  Health: \(smart.passed.map { $0 ? "passed" : "failed" } ?? "unavailable")")
            Terminal.line("  Lifetime host writes  \(Terminal.bytes(smart.lifetimeWriteBytes))")
            if let warning = smart.warnings.first { Terminal.line("  Notice  \(warning)") }
        }
        if let live = row.latestLive, live.smart?.counters["data_units_written"] == nil {
            Terminal.line("  Latest attempt has no SMART write counter.")
        }
        if let issue = row.latestLive?.issue { Terminal.line("  Collection: \(issue)") }
        Terminal.line("  Observed interval writes  \(Terminal.bytes(row.observedWriteBytes))")
        Terminal.line("  Intervals: \(row.intervals.count); flagged: \(row.intervals.filter { !$0.flags.isEmpty }.count)")
        Terminal.line("  Qualified peak  " + Terminal.rate(row.qualifiedPeakBytesPerSecond))
        if row.latestLive != nil && row.latestLive?.collectorSession == nil {
            Terminal.line("  Legacy or manual endpoints. Continuous monitoring is unverified.")
        }
        if !status, let last = row.intervals.last {
            Terminal.line("  Last interval ending \(Terminal.timestamp(last.end))  \(Terminal.rate(last.writeBytesPerSecond))")
            if !last.flags.isEmpty { Terminal.line("  " + last.flags.joined(separator: " • ")) }
        }
        if let layer = row.activeDetectionSource { Terminal.line("  Latest detection source: \(layer)") }
        if let swap = row.latestLive?.system?.swapUsed { Terminal.line("  Swap used  \(Terminal.bytes(String(swap)))") }
        if !status {
            Terminal.line("  Imported checkpoints: \(row.importedCheckpoints)")
            if let checkpoint = row.latestCheckpoint {
                Terminal.line("  Last checkpoint: \(Terminal.timestamp(checkpoint.time)); host write bytes: \(checkpoint.smart?.lifetimeWriteBytes ?? "unavailable")")
            }
        }
    }
}

private struct Doctor: Encodable {
    let os: String
    let smartctlFound: Bool
    let smartctlInstall: String
    let devices: [Device]
    let system: SystemMetrics
    let bootIdentityAvailable: Bool
    let processCoverage: ProcessCoverage?
    let smart: [String: SMART]
    let failures: [String]
    let sqliteIntegrity: Bool?
    let historyStatus: String?
    let diagnostics: String
}

private func discover(state: URL, doctor: Bool, json: Bool) throws {
    // Release the read transaction before APFS discovery and SMART subprocesses.
    let context = try History.existing(in: state).map { history in
        (salt: history.salt, integrity: doctor ? try history.integrity() : nil)
    }
    // A disposable key preserves internal selection checks without issuing
    // device identifiers that could be mistaken for stable historical keys.
    let registry = try NativeCollectors.devices(salt: context?.salt ?? UUID().uuidString)
    var devices = registry
    var failures: [String] = []
    do { devices = try APFS.attaching(APFS.inventory(), to: registry) }
    catch { failures.append(error.localizedDescription + "; using registry topology") }
    let visible = context == nil ? devices.map { $0.withoutHistoryID() } : devices
    if !json && context == nil {
        Terminal.line("No history yet. Device IDs become available after writewake sample. Use --state DIRECTORY for an existing history.")
    }
    if !doctor {
        if json { try emit(visible); return }
        if devices.isEmpty { Terminal.line("No physical storage devices detected.") }
        for disk in devices {
            let identity = context == nil ? "ID pending" : disk.id ?? "unknown identity"
            Terminal.line("\(disk.bsdName)  \(disk.model ?? "unknown model")  \(identity)  \(disk.monitored ? "eligible" : "unselected")")
        }
        for failure in failures { Terminal.line(failure) }
        return
    }
    let executable = SmartctlProvider.discover()
    var smart: [String: SMART] = [:]
    if let executable {
        let provider = SmartctlProvider(executable: executable)
        for disk in devices where disk.monitored {
            do { smart[disk.bsdName] = try provider.read(disk) }
            catch { failures.append(disk.bsdName + ": " + error.localizedDescription) }
        }
    }
    let result = Doctor(os: ProcessInfo.processInfo.operatingSystemVersionString,
                        smartctlFound: executable != nil,
                        smartctlInstall: "Install smartmontools via a trusted package source and add smartctl to PATH.",
                        devices: visible, system: NativeCollectors.system(),
                        bootIdentityAvailable: NativeCollectors.bootIdentity() != nil,
                        processCoverage: try? NativeSampler().sample(devices: devices).coverage,
                        smart: smart, failures: failures, sqliteIntegrity: context?.integrity,
                        historyStatus: context == nil ? "absent" : nil,
                        diagnostics: "fs_usage requires separately authorized privileged execution")
    if json { try emit(result) }
    else {
        print(result.os)
        print("smartctl: " + (result.smartctlFound ? "found" : result.smartctlInstall))
        let integrity = result.sqliteIntegrity.map { $0 ? "ok" : "failed" } ?? "not checked (no history)"
        Terminal.line("Physical devices: \(devices.count)  SQLite integrity: \(integrity)")
        for (disk, sample) in smart.sorted(by: { $0.key < $1.key }) {
            print("\(disk): \(sample.counters.count) NVMe fields; smartctl exit \(sample.exitStatus)")
        }
        if let coverage = result.processCoverage { print("Readable processes: \(coverage.readable)/\(coverage.listed)") }
        for failure in failures { Terminal.line(failure) }
        print(result.diagnostics)
    }
}

private func run() throws {
    var values = Array(CommandLine.arguments.dropFirst())
    if values.first == "help" {
        let json = values.contains("--json")
        values.removeAll { $0 == "--json" }
        guard values.count <= 2 else { throw WritewakeError("Use writewake help COMMAND") }
        try Guide.show(values.dropFirst().first, json: json)
        return
    }
    let rootOptions = ["-h", "--help", "--version", "--json", "--state"]
    let implicit = values.first.map { rootOptions.contains($0) } ?? true
    let requested = implicit ? "overview" : values.removeFirst()
    if values.contains("-h") || values.contains("--help") {
        try Guide.show(implicit ? nil : requested, json: values.contains("--json"))
        return
    }
    let command = Guide.aliases[requested] ?? requested
    var args = Arguments(values: values)
    if command == "version" || args.flag("--version") {
        let json = args.flag("--json")
        try args.done()
        if json { try emit(["version": Terminal.version]) } else { print("writewake " + Terminal.version) }
        return
    }
    if ["setup", "uninstall"].contains(command) {
        let json = args.flag("--json")
        try args.done()
        try Guide.show(command, json: json)
        return
    }
    if command == "overview" || command == "health" {
        let json = args.flag("--json")
        let path = try args.option("--state")
        try args.done()
        guard path?.isEmpty != true else { throw WritewakeError("Supply a directory after --state") }
        try overview(path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultState(), json: json, healthOnly: command == "health")
        return
    }
    if command == "process-probe" {
        let duration = try args.option("--seconds") ?? "15"
        let details = args.flag("--details")
        try args.done()
        guard let seconds = UInt32(duration), (1...300).contains(seconds) else {
            throw WritewakeError("Expected a duration from 1 to 300 seconds")
        }
        let sampler = NativeSampler()
        _ = try sampler.sample(devices: [])
        let probeStart = Date()
        Thread.sleep(forTimeInterval: Double(seconds))
        let frame = try sampler.sample(devices: [], ownershipBreakdown: true)
        struct ProbeResult: Encodable {
            let effectiveUID: UInt32
            let coverage: ProcessCoverage
            let observedProcessReadBytes: String?
            let observedProcessWriteBytes: String
            let start: Date
            let end: Date
            let contributors: [ProcessContribution]?
            let resources: CollectorResources
        }
        let resources = CollectorResources.current(elapsedSeconds: frame.time.timeIntervalSince(probeStart), nativeSamples: 2)
        try emit(ProbeResult(effectiveUID: geteuid(), coverage: frame.coverage,
                             observedProcessReadBytes: frame.observedProcessReadBytes,
                             observedProcessWriteBytes: frame.observedProcessWriteBytes,
                             start: probeStart, end: frame.time, contributors: details ? frame.processes : nil,
                             resources: resources))
        return
    }
    if command == "trace-summary" {
        var disks: Set<String> = []
        while let disk = try args.option("--disk") {
            guard disk.wholeMatch(of: /disk[0-9]+(?:s[0-9]+)*/) != nil else {
                throw WritewakeError("Expected a BSD disk name")
            }
            disks.insert(disk)
        }
        try args.done()
        guard !disks.isEmpty else { throw WritewakeError("Supply at least one discovered disk with --disk") }
        var parser = TraceAggregator(devices: disks)
        var pending = [UInt8]()
        var oversized = false
        while let chunk = try FileHandle.standardInput.read(upToCount: 8192), !chunk.isEmpty {
            for byte in chunk {
                if byte == 10 {
                    if oversized { parser.omitOversizedLine() }
                    else { parser.ingest(String(decoding: pending, as: UTF8.self)) }
                    pending.removeAll(keepingCapacity: true)
                    oversized = false
                } else if pending.count < 16_384 {
                    pending.append(byte)
                } else {
                    oversized = true
                }
            }
        }
        if oversized { parser.omitOversizedLine() }
        else if !pending.isEmpty { parser.ingest(String(decoding: pending, as: UTF8.self)) }
        try emit(parser.summary)
        return
    }
    if ["pilot-trust", "pilot-prepare", "pilot-health", "pilot-reset"].contains(command) {
        try pilotCommand(command, &args)
        return
    }
    let pilot = command == "watch" && args.flag("--pilot")
    let managed = command == "watch" && args.flag("--launchd")
    let explicitProvider = command == "watch" ? try args.option("--smartctl") : nil
    let known = ["doctor", "devices", "sample", "status", "report", "import", "export", "watch", "anomalies", "processes", "incidents", "inspect", "capture", "pause", "resume", "prune", "backup"]
    guard known.contains(command) else { throw WritewakeError("Unknown command: " + command) }
    let stateOption = try args.option("--state")
    guard stateOption?.isEmpty != true else { throw WritewakeError("Supply a directory after --state") }
    if pilot && (stateOption == nil || explicitProvider == nil || args.values.contains("--auto-capture")) {
        throw WritewakeError("Pilot watch requires --state and --smartctl and disables automatic capture")
    }
    let pilotState = try stateOption.flatMap { pilot ? try PilotState($0) : nil }
    let provider: SmartctlProvider?
    do {
        provider = try explicitProvider.map {
            SmartctlProvider(executable: URL(fileURLWithPath: try approvedSMART($0)))
        }
    } catch {
        if let pilotState { recordPilotStartupFailure(error, state: pilotState) }
        throw error
    }
    if let pilotState, try PilotHealth.bytes(in: pilotState.directory) >= PilotPolicy().storageStop {
        throw WritewakeError("Pilot storage stop threshold reached before opening history")
    }
    let state = try pilotState?.directory ?? stateOption.map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? defaultState()
    let json = args.flag("--json")
    let device = ["report", "export", "import"].contains(command) ? try args.option("--device") : nil
    let budget = try takeInt(&args, "--budget-mb", 100)
    guard (1...2000).contains(budget) else { throw WritewakeError("Storage budget must be 1–2000 MB") }
    if command == "doctor" || command == "devices" {
        try args.done()
        return try discover(state: state, doctor: command == "doctor", json: json)
    }
    func openHistory() throws -> History {
        do {
            if Guide.queries.contains(command) { return try History(reading: state) }
            return try History(directory: state, storageBudgetBytes: budget * 1_000_000, compactIfNew: command == "watch")
        } catch {
            if let pilotState { recordPilotStartupFailure(error, state: pilotState, storage: true) }
            throw error
        }
    }

    switch command {
    case "sample":
        try args.done()
        let history = try openHistory()
        let rows = try collect(history, devices: NativeCollectors.devices(salt: history.salt),
                               provider: SmartctlProvider.discover().map(SmartctlProvider.init))
        if json { try emit(rows) }
        else {
            for row in rows {
                Terminal.line("\(row.device)  " + (row.issue ?? (row.hasWriteUnits
                    ? "sample stored" : "partial sample stored, SMART write counter unavailable")))
            }
        }
        if rows.allSatisfy({ $0.smart?.counters.isEmpty != false }) { exit(2) }
    case "status", "report":
        let today = args.flag("--today")
        let lifetime = args.flag("--lifetime")
        let days = try args.option("--days")
        try args.done()
        guard [today, lifetime, days != nil].filter({ $0 }).count <= 1,
              command != "status" || (!today && !lifetime && days == nil) else {
            throw WritewakeError("Choose a single reporting window")
        }
        let since: Date?
        if let days {
            guard let n = Int(days), (1...36500).contains(n) else { throw WritewakeError("Invalid day count") }
            since = Calendar.current.date(byAdding: .day, value: -n, to: Date())
        } else {
            since = today || command == "status" ? Calendar.current.startOfDay(for: Date()) : nil
        }
        let history = try openHistory()
        var reports = Reports.summarize(try history.read(device: device), since: since)
        if command == "status" {
            let window = try history.latestNativeWindow()
            for index in reports.indices where reports[index].machine == history.machine {
                if let window, (0..<360).contains(Date().timeIntervalSince(window.end)),
                   window.qualifiedBlockDevices?.contains(reports[index].device) == true {
                    reports[index].activeDetectionSource = "block"
                } else if let sample = reports[index].latestLive,
                          sample.smart?.counters["data_units_written"] != nil,
                          sample.time <= Date(),
                          Date().timeIntervalSince(sample.time) < (sample.expectedInterval ?? 300) * 1.5 {
                    reports[index].activeDetectionSource = "smart"
                } else { reports[index].activeDetectionSource = "unavailable or stale" }
            }
        }
        if json { try emit(reports) }
        else {
            if command == "status" { Terminal.line("Monitoring  " + (try monitoringSummary(state))) }
            show(reports, status: command == "status")
        }
    case "import":
        guard args.values.count == 1 else { throw WritewakeError("Provide one import file") }
        let data = try readBounded(args.values[0])
        let history: History
        let rows: [StorageSample]
        if let archive = try? JSON.decoder().decode(HistoryExport.self, from: data) {
            guard archive.version == 1, device == nil else { throw WritewakeError("Unsupported export version or device override") }
            history = try openHistory()
            rows = archive.measurements.map { row in
                guard row.source == "live" else { return row }
                var imported = row
                imported.source = "writewake-export"
                return imported
            }
        } else {
            let smart = try SMART.parse(data)
            guard let date = smart.timestamp, !smart.counters.isEmpty, let device, !device.isEmpty else {
                throw WritewakeError("SMART import needs timestamped NVMe counters and an explicit --device identity")
            }
            history = try openHistory()
            rows = [StorageSample(machine: history.machine, device: device, time: date, source: "smartctl-json", smart: smart)]
        }
        let inserted = try history.append(rows)
        if json { try emit(["inserted": inserted, "duplicates": rows.count - inserted]) }
        else { print("Imported \(inserted); duplicates \(rows.count - inserted)") }
    case "export":
        let format = try args.option("--format") ?? "json"
        try args.done()
        guard ["json", "csv"].contains(format) else { throw WritewakeError("Expected json or csv") }
        // A shell redirect creates the file with the shell's umask, often 0644. Keep the archive private.
        var output = stat()
        if fstat(STDOUT_FILENO, &output) == 0, output.st_mode & S_IFMT == S_IFREG, output.st_mode & 0o077 != 0,
           fchmod(STDOUT_FILENO, output.st_mode & 0o700) != 0 {
            throw WritewakeError("Export file is readable by other users. Write to a private file.")
        }
        let rows = try openHistory().read(device: device)
        if format == "json" { try emit(HistoryExport(rows)) }
        else {
            func csv(_ value: String) -> String {
                let prefix = value.first.map { "=+-@\t\r".contains($0) } == true ? "'" : ""
                return "\"" + (prefix + value).replacingOccurrences(of: "\"", with: "\"\"") + "\""
            }
            print("machine,device,source,time_utc,nvme_data_units_written,nvme_data_units_read,host_writes,host_reads")
            let date = ISO8601DateFormatter()
            for row in rows {
                let fields = [row.machine, row.device, row.source, date.string(from: row.time)]
                    + ["data_units_written", "data_units_read", "host_writes", "host_reads"].map { row.smart?.counters[$0] ?? "" }
                print(fields.map(csv).joined(separator: ","))
            }
        }
    case "processes":
        let history = try openHistory()
        let days = try args.option("--days")
        let group = try args.option("--group")
        try args.done()
        if days != nil || group != nil {
            guard let n = Int(days ?? "1"), (1...30).contains(n),
                  let grouping = ProcessReport.Grouping(rawValue: group ?? "process") else {
                throw WritewakeError("Expected 1–30 days and a supported grouping")
            }
            let windows = try history.windows(since: Date().addingTimeInterval(-Double(n) * 86400), limit: 10080)
            let result = ProcessReport(windows: windows, grouping: grouping)
            if json { try emit(result) }
            else {
                print("\(result.windows) windows; contributor totals are lower bounds")
                for row in result.contributors { Terminal.line("\(row.writtenBytes) bytes  \(row.label)") }
            }
        } else {
            let window = try history.latestNativeWindow()
            if json { try emit(window) }
            else if let window {
                print("Observed \(window.frames) process frames through \(Terminal.timestamp(window.end))")
                print("Last frame readable: \(window.latestCoverage.readable)/\(window.latestCoverage.listed)")
                for writer in window.contributors {
                    Terminal.line("\(writer.observedWriteBytes) bytes  \(writer.application ?? writer.name ?? "PID " + String(writer.pid))")
                }
            } else { print("No persisted native process observations") }
        }
    case "anomalies":
        try args.done()
        let rows = try openHistory().anomalies()
        if !json && !rows.isEmpty { Terminal.line("Use writewake inspect ID for trigger evidence. Rules may overlap.") }
        if json { try emit(rows) }
        else if rows.isEmpty { print("No recorded anomalies.") }
        else { for row in rows { Terminal.line("\(Terminal.timestamp(row.end))  \(row.id)  \(row.reason)") } }
    case "incidents":
        try args.done()
        let rows = try openHistory().incidentReferences()
        if json { try emit(rows) }
        else if rows.isEmpty { print("No recorded incidents.") }
        else { for row in rows { Terminal.line("\(Terminal.timestamp(row.time))  \(row.id)  \(row.disposition)") } }
    case "inspect":
        guard args.values.count == 1, let id = UUID(uuidString: args.values[0]) else {
            throw WritewakeError("Provide one incident or anomaly UUID")
        }
        let history = try openHistory()
        let direct = try history.incidents(id: id).first
        let anomaly = try history.anomaly(direct?.anomalyID ?? id)
        let captures = try direct.map { [$0] } ?? history.incidents(anomaly: id)
        guard anomaly != nil || !captures.isEmpty else { throw WritewakeError("Incident or anomaly not found") }
        let followup = try anomaly.flatMap { try history.followup($0.id) }
        if json { try emit(IncidentDetail(anomaly: anomaly, captures: captures, nextObservation: followup)) }
        else {
            if let anomaly { describe(anomaly) }
            if let followup { print("Next native observation: \(Terminal.timestamp(followup.time))") }
            for capture in captures { describe(capture) }
        }
    case "pause", "resume":
        try args.done()
        try openHistory().setDiagnosticsPaused(command == "pause")
        let disposition = command == "pause" ? "Automatic diagnostics paused" : "Automatic diagnostics resumed"
        if json { try emit(["status": disposition]) } else { print(disposition) }
    case "backup":
        let compact = args.flag("--compact")
        let legacy = args.flag("--legacy")
        guard !(compact && legacy) else { throw WritewakeError("Choose either --legacy or --compact") }
        guard args.values.count == 1 else { throw WritewakeError("Provide one new backup file path") }
        try openHistory().backup(to: URL(fileURLWithPath: args.values[0]),
                                 format: compact ? .compact : legacy ? .legacy : .original)
        if json { try emit(["status": "backup complete"]) } else { print("Backup complete") }
    case "prune":
        let days = try takeInt(&args, "--days", 30)
        try args.done()
        guard (1...365).contains(days) else { throw WritewakeError("Use --days 1 through 365") }
        try openHistory().pruneDiagnostics(retentionDays: days)
    case "capture":
        let duration = try takeInt(&args, "--duration", 60)
        let policy = try CapturePolicy(duration: duration)
        let input = args.flag("--trace-stdin")
        let value = try args.option("--anomaly")
        try args.done()
        let anomaly = value.flatMap(UUID.init(uuidString:))
        if value != nil, anomaly == nil { throw WritewakeError("Invalid anomaly UUID") }
        if let anomaly, try History(reading: state).anomaly(anomaly) == nil {
            throw WritewakeError("Unknown anomaly UUID")
        }
        let history = try openHistory()
        let signals = SignalScope()
        let incident = try withExtendedLifetime(signals) {
            try capture(history, state: state, policy: policy, anomaly: anomaly, automatic: false,
                        externalInput: input, cancellation: signals.cancellation)
        }
        if json { try emit(incident) } else { describe(incident) }
        if !["usable", "no-relevant-activity"].contains(incident.diagnosticOutcome) {
            exit(incident.diagnosticOutcome == "cancelled" ? 130 : incident.diagnosticOutcome == "partial" ? 3 : 2)
        }
    case "watch":
        let cadence = try takeInt(&args, "--interval", 30)
        let metrics = args.flag("--metrics")
        let quiet = args.flag("--quiet")
        let automatic = args.flag("--auto-capture")
        let suppressOnBattery = args.flag("--suppress-on-battery")
        let smartCadence = try takeInt(&args, "--smart-interval", 300)
        let historyMinutes = try takeInt(&args, "--history-minutes", 15)
        let runtime = try takeInt(&args, "--runtime", 0)
        let countString = try args.option("--count")
        let count = countString.flatMap(Int.init)
        let smartRate = try takeRate(&args, "--write-gb-hour", 20)
        let blockRate = try takeRate(&args, "--block-gb-hour", 40)
        let sustainedRate = try takeRate(&args, "--sustained-gb-hour", 20)
        let minimum = try takeInt(&args, "--block-min-bytes", 64_000_000)
        let sustainedCount = try takeInt(&args, "--sustained-count", 3)
        let capturePolicy = try CapturePolicy(duration: takeInt(&args, "--capture-duration", 60),
                                              cooldown: takeInt(&args, "--capture-cooldown", 900),
                                              dailyLimit: takeInt(&args, "--capture-daily-limit", 10),
                                              suppressOnBattery: suppressOnBattery)
        try args.done()
        guard [15, 30, 60, 300].contains(cadence), (60...3600).contains(smartCadence),
              smartCadence % cadence == 0, (1...60).contains(historyMinutes), !(json && quiet),
              (0...604800).contains(runtime), minimum > 0, countString == nil || count.map({ $0 > 0 }) == true else {
            throw WritewakeError("Use --interval 15, 30, 60 or 300, a multiple of it for --smart-interval (60–3600), positive counts, and only one of --quiet or --json.")
        }
        let detection = try DetectionPolicy(blockRate: blockRate, blockMinimumBytes: UInt64(minimum),
                                            sustainedRate: sustainedRate, sustainedCount: sustainedCount,
                                            smartRate: smartRate)
        let history = try openHistory()
        let lock = try StateLock(directory: state, name: "watch.lock")
        let signals = SignalScope()
        let start = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let outcome = try withExtendedLifetime((lock, signals)) {
            let session = try pilotState.map { try PilotSession($0) }
            defer {
                if let session, session.health.running {
                    session.health.pausedReason = "Collector stopped on an unsafe runtime error"
                    try? session.finish()
                }
            }
            let result = try watch(history, state: state, cadence: cadence, smartCadence: smartCadence, historySeconds: historyMinutes * 60,
                      count: count, runtime: runtime, detection: detection, capturePolicy: capturePolicy, automatic: automatic,
                      cancellation: signals.cancellation, json: json, quiet: quiet,
                      providerOverride: provider, pilot: session,
                      executable: managed && !pilot ? CommandLine.arguments[0] : nil)
            if let reason = session?.health.pausedReason { throw WritewakeError(reason) }
            return result
        }
        if metrics {
            let elapsed = Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) - start) / 1e9
            let resource = CollectorResources.current(elapsedSeconds: elapsed, nativeSamples: outcome.iterations,
                                                      peakIterationMilliseconds: outcome.peakMilliseconds,
                                                      peakIterationCPUPercent: outcome.peakCPUPercent)
            FileHandle.standardError.write(try JSON.encoder().encode(resource) + Data([10]))
        }
        if outcome.replaced {
            // launchd restarts unsuccessful exits, which starts the new executable.
            FileHandle.standardError.write(Data("writewake: executable replaced, restarting\n".utf8))
            exit(75)
        }
    default: throw WritewakeError("Unsupported command")
    }
}


private func defaultState() throws -> URL {
    try StateDirectory.resolve(support: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support"))
}

umask(0o077)
do {
    try run()
} catch {
    let topic = CommandLine.arguments.dropFirst().first.flatMap { Guide.entries[$0] == nil ? nil : $0 + " " } ?? ""
    let message = "writewake: " + Terminal.safe(error.localizedDescription) + "\nTry writewake " + topic + "--help\n"
    FileHandle.standardError.write(Data(message.utf8))
    // launchd retries unsuccessful exits. Configuration and safety failures require operator review.
    exit(CommandLine.arguments.dropFirst().first == "watch" && CommandLine.arguments.contains("--launchd") ? 0 : 1)
}
