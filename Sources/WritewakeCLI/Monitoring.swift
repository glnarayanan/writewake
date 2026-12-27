import Darwin
import Foundation
import WritewakeCore

struct IncidentDetail: Encodable {
    let anomaly: Anomaly?
    let captures: [Incident]
    let nextObservation: NativeFrame?
}

final class SignalScope {
    let cancellation = CaptureCancellation()
    private var handlers: [DispatchSourceSignal] = []

    init() {
        for code in [SIGINT, SIGTERM] {
            signal(code, SIG_IGN)
            let handler = DispatchSource.makeSignalSource(signal: code, queue: .global())
            handler.setEventHandler { [cancellation] in cancellation.cancel() }
            handler.resume()
            handlers.append(handler)
        }
    }

    deinit {
        for handler in handlers { handler.cancel() }
        signal(SIGINT, SIG_DFL)
        signal(SIGTERM, SIG_DFL)
    }
}

func takeInt(_ args: inout Arguments, _ name: String, _ defaultValue: Int) throws -> Int {
    guard let value = try args.option(name) else { return defaultValue }
    guard let result = Int(value) else { throw WritewakeError("Invalid integer for " + name) }
    return result
}

func takeRate(_ args: inout Arguments, _ name: String, _ defaultValue: Double) throws -> Double {
    let value = try args.option(name) ?? String(defaultValue)
    guard let rate = Double(value), rate > 0, rate.isFinite else { throw WritewakeError("Invalid rate for " + name) }
    return rate / 3600 * 1e9
}

func describe(_ anomaly: Anomaly) {
    Terminal.line("\(anomaly.id)  \(Terminal.timestamp(anomaly.end))  \(anomaly.reason)")
    let device = anomaly.trigger?.device ?? anomaly.smartTrigger?.device ?? "machine-wide"
    Terminal.line("  Scope: \(device)")
    let bytes = anomaly.trigger?.bytesWritten.map(String.init) ?? anomaly.smartTrigger?.interval.writeBytes
        ?? anomaly.process.map { String($0.writtenBytes) }
    if anomaly.detection?.periodStart == nil, let bytes { Terminal.line("  Trigger interval writes: \(bytes) bytes") }
    if let detection = anomaly.detection {
        Terminal.line("  \(detection.layer.rawValue) \(detection.rule): \(detection.observed) \(detection.units); threshold \(detection.threshold)")
        if let start = detection.periodStart, let end = detection.periodEnd {
            Terminal.line("  Evaluated period: \(Terminal.timestamp(start)) to \(Terminal.timestamp(end))")
        }
        if let baseline = detection.baseline {
            Terminal.line("  Baseline: \(baseline) from \(detection.baselineObservations) observations")
        }
    }
    if let disposition = anomaly.captureDisposition { Terminal.line("  Capture: \(disposition)") }
    Terminal.line("  Pre-trigger frames: \(anomaly.preceding.count); trigger frames: \(anomaly.triggeringWindow?.count ?? 1)")
    for writer in (anomaly.triggeringWindow.flatMap(NativeWindow.init)?.contributors.prefix(5) ?? []) {
        Terminal.line("  Observed interval contributor: \(writer.application ?? writer.name ?? "unresolved"), \(writer.observedWriteBytes) bytes")
    }
}

func describe(_ incident: Incident) {
    Terminal.line("\(incident.id)  \(incident.disposition)")
    if let anomalyID = incident.anomalyID { Terminal.line("  Trigger: \(anomalyID)") }
    if let trace = incident.trace {
        let summary = trace.summary
        let assessment = trace.assessment
        let duration = String(format: "%.2f s", trace.ended.timeIntervalSince(trace.started))
        let coverage = assessment.supportedFraction.map { String(format: "%.1f%%", $0 * 100) } ?? "unavailable"
        Terminal.line("  Trace \(duration), execution \(assessment.execution), collection \(assessment.collection), evidence \(assessment.evidence)")
        Terminal.line("  Parsing \(assessment.parsing), \(assessment.supportedLines)/\(summary.lines) supported (\(coverage)), \(summary.malformed) malformed, \(summary.unsupported) unsupported")
        Terminal.line("  Relevant events: \(assessment.relevantLines), excluded: \(summary.excluded). Detail limits: \(summary.overflowEvents) overflow, \(summary.unknownDeviceEvents ?? 0) unknown disk, \(summary.missingByteEvents ?? 0) missing byte counts")
        if let guidance = trace.guidance { Terminal.line("  Next check: " + guidance) }
        let operations = summary.eventsByOperation ?? [:]
        for op in Set(operations.keys).union(summary.bytesByOperation?.keys.map { $0 } ?? []).sorted() {
            Terminal.line("  \(op): \(operations[op].map(String.init) ?? "unknown") events, \(summary.bytesByOperation?[op].map(String.init) ?? "unknown") bytes")
        }
        let categories = (summary.bytesByCategory ?? [:]).sorted {
            $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
        }.prefix(3)
        if !categories.isEmpty {
            Terminal.line("  Top trace categories: " + categories.map { "\($0.key) \($0.value) B" }.joined(separator: ", "))
        }
    }
    for (device, delta) in incident.hostIntervals.sorted(by: { $0.key < $1.key }) {
        let seconds = delta.wallSeconds.map { String(format: "%.3f s", $0) } ?? "unknown duration"
        Terminal.line("  SMART \(device.prefix(12)): \(delta.writeBytes ?? "unavailable") host write bytes over \(seconds)")
        if let block = incident.after?.frame?.block.first(where: { $0.device == device }) {
            let window = String(format: "%.3f s", block.elapsedSeconds)
            Terminal.line("  Block driver: \(block.bytesWritten.map(String.init) ?? "unavailable") write bytes over \(window)")
            if let bytes = block.bytesWritten, let host = delta.writeBytes.flatMap(Double.init), host > 0 {
                Terminal.line("  Block vs. SMART write difference: " + String(format: "%+.2f%%", (Double(bytes) - host) / host * 100))
            }
        }
    }
    for block in incident.after?.frame?.block ?? [] where incident.hostIntervals[block.device] == nil {
        Terminal.line("  Block \(block.device.prefix(12)): \(block.bytesWritten.map(String.init) ?? "unavailable") write bytes")
    }
    if let frame = incident.after?.frame {
        let window = frame.elapsedSeconds.map { String(format: "%.3f s", $0) } ?? "unknown duration"
        Terminal.line("  Observed process write deltas: \(frame.observedProcessWriteBytes) bytes over \(window), \(frame.coverage.comparable) comparable processes")
        for row in frame.processes.prefix(3) where row.writtenBytes > 0 {
            Terminal.line("    \(row.application ?? row.name ?? "PID " + String(row.pid)): \(row.writtenBytes) interval write bytes")
        }
    }
    if incident.before != nil, incident.after != nil {
        Terminal.line("  Logical swap-outs: \(incident.logicalSwapOutBytes ?? "unavailable") bytes, swap-used change: \(incident.swapUsedChangeBytes ?? "unavailable") bytes")
    }
    // Split so Swift 6.1 can type-check it in time.
    let issues = (incident.before?.issues ?? []) + (incident.after?.issues ?? [])
    let readings = (incident.before?.smart ?? []) + (incident.after?.smart ?? [])
    let warnings = issues + readings.flatMap { $0.smart?.warnings ?? [] }
    for item in Set(warnings).sorted() { Terminal.line("  Collection: \(item)") }
    Terminal.line("  Windows and accounting layers differ. Swap correlation and process totals do not establish physical attribution.")
    if incident.trace?.status == "external-input" { Terminal.line("  External trace input has unverified provenance and timing.") }

}

func capture(_ history: History, state: URL, policy: CapturePolicy, anomaly: UUID?, automatic: Bool,
             externalInput: Bool = false, cancellation: CaptureCancellation) throws -> Incident {
    let pending = Incident(anomalyID: anomaly, disposition: "Capture started or interrupted before finalization")
    let lock: StateLock
    do { lock = try StateLock(directory: state, name: "capture.lock") }
    catch {
        let suppressed = Incident(id: pending.id, time: pending.time, anomalyID: anomaly,
                                  disposition: "Capture lock unavailable: " + error.localizedDescription)
        try history.recordIncident(suppressed)
        return suppressed
    }
    return try withExtendedLifetime(lock) {
        let battery = NativeCollectors.system().powerSource?.lowercased().contains("battery")
        if let reason = try history.beginCapture(pending, automatic: automatic, policy: policy, battery: battery) {
            return Incident(id: pending.id, time: pending.time, anomalyID: anomaly, disposition: reason)
        }
        let sampler = NativeSampler()
        let provider = SmartctlProvider.discover().map(SmartctlProvider.init)
        func snapshot(before: Bool) -> CaptureSnapshot {
            let time = Date()
            let system = NativeCollectors.system()
            var devices: [Device] = []
            var issues: [String] = []
            do { devices = try NativeCollectors.devices(salt: history.salt) }
            catch { issues.append(error.localizedDescription) }
            var frame: NativeFrame?
            if !before { frame = try? sampler.sample(devices: devices, system: system) }
            let smart = measure(history, devices: devices, provider: provider, system: system)
            if before { frame = try? sampler.sample(devices: devices, system: system) }
            issues.append(contentsOf: smart.compactMap(\.issue))
            if let issue = frame?.issue { issues.append(issue) }
            if devices.isEmpty { issues.append("No physical disks discovered") }
            return CaptureSnapshot(time: time, frame: frame, system: system, smart: smart, blockCounters: devices,
                                   issues: issues, cumulativeLeaders: sampler.currentLeaders())
        }
        // Inventory can cost a subprocess launch, so collect it only for captures and reporting.
        let relationships = (try? APFS.inventory()) ?? [:]
        let before = snapshot(before: true)
        var trace: TraceRun?
        let disposition: String
        do {
            let inventory = APFS.attaching(relationships, to: before.blockCounters)
            let disks = Set(inventory.filter(\.monitored).flatMap { [$0.bsdName] + $0.relatedMedia })
            guard !disks.isEmpty else { throw WritewakeError("No monitored disk selectors available") }
            trace = try externalInput
                ? TraceCapture.readStandardInput(duration: policy.duration, devices: disks, cancellation: cancellation)
                : TraceCapture.run(duration: policy.duration, devices: disks, cancellation: cancellation)
            disposition = trace?.assessment.outcome ?? "Trace unavailable"
        } catch { disposition = "Trace unavailable: " + error.localizedDescription }
        let after = snapshot(before: false)
        let result = Incident(id: pending.id, time: pending.time, anomalyID: anomaly, disposition: disposition,
                              before: before, after: after, trace: trace)
        try history.recordIncident(result)
        return result
    }
}

func watch(_ history: History, state: URL, cadence: Int, smartCadence: Int, historySeconds: Int, count: Int?, runtime: Int,
           detection: DetectionPolicy, capturePolicy: CapturePolicy, automatic: Bool,
           cancellation: CaptureCancellation, json: Bool, quiet: Bool,
           providerOverride: SmartctlProvider? = nil, pilot: PilotSession? = nil, executable: String? = nil)
    throws -> (iterations: Int, peakMilliseconds: Double, peakCPUPercent: Double, replaced: Bool) {
    let sampler = NativeSampler(historySeconds: historySeconds)
    let provider = providerOverride ?? SmartctlProvider.discover().map(SmartctlProvider.init)
    let clock = ContinuousClock()
    let stop = runtime > 0 ? clock.now.advanced(by: .seconds(runtime)) : nil
    var nextSMART = clock.now
    var nextPersistence = clock.now
    var nextNative = clock.now
    var nextPrune = clock.now
    var precedingSMART: [String: SMARTWriteChain] = [:]
    var session = UUID()
    var previousDevices: Set<String>?
    var lastMeasurements: [String: StorageSample] = [:]
    var awaitingFollowup: [UUID] = []
    var followups: [(ids: [UUID], frame: NativeFrame)] = []
    var lastPersistence = clock.now
    var iterations = 0
    var polls = 0
    var peakMilliseconds = 0.0
    var peakCPUPercent = 0.0
    var pending: [NativeFrame] = []
    // SMART polls wait in memory with native frames until the next batched commit.
    var buffered: [StorageSample] = []
    var latestPollComplete: Bool?
    var detector = Detector(policy: detection)
    let installed = executable.flatMap(fileIdentity)
    var replaced = false
    func log(_ error: Error) { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
    func commit(_ samples: [StorageSample]) throws {
        var window = NativeWindow(pending, cadence: cadence)
        window?.collectorSession = session
        try history.append(samples, nativeWindow: window, followups: followups)
        pending.removeAll(keepingCapacity: true)
        followups.removeAll(keepingCapacity: true)
    }

    while pilot?.health.pausedReason == nil, !cancellation.cancelled, count.map({ iterations < $0 }) ?? true {
        let deadline = stop.map { min($0, nextNative) } ?? nextNative
        let delay = clock.now.duration(to: deadline).components
        cancellation.wait(seconds: Double(delay.seconds) + Double(delay.attoseconds) / 1e18)
        if cancellation.cancelled || (stop.map { clock.now >= $0 } ?? false) { break }
        // A missing file is mid-upgrade or uninstalled; only a different file means a new version.
        if let installed, let current = executable.flatMap(fileIdentity), current != installed {
            replaced = true
            break
        }
        let woke = pilot?.observeWake() ?? false
        let priorNativeFailures = pilot?.health.nativeFailures
        let priorStorageWarning = pilot.map { $0.health.storageBytes >= $0.policy.storageWarning }
        if let pilot {
            try pilot.checkStorage()
            if pilot.health.pausedReason != nil { break }
        }
        var storageError: String?
        var persistenceAttempted = false
        func reportStorageError(_ error: Error) {
            storageError = error.localizedDescription
            log(error)
        }
        let start = clock.now
        let CPU = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let devices: [Device]
        var discoveryIssue: String?
        do { devices = try NativeCollectors.devices(salt: history.salt) }
        catch { log(error); discoveryIssue = error.localizedDescription; devices = [] }
        let selected = devices.filter(\.monitored)
        let groups = Dictionary(grouping: selected.compactMap(\.id), by: { $0 })
        let activeDevices = Set(groups.filter { $0.value.count == 1 }.keys)
        // Rotate once per inventory transition, including loss of an unambiguous ID.
        if let previousDevices, previousDevices != activeDevices { session = UUID() }
        previousDevices = activeDevices
        detector.retainDevices(activeDevices)
        precedingSMART = precedingSMART.filter { activeDevices.contains($0.key) }
        lastMeasurements = lastMeasurements.filter { activeDevices.contains($0.key) }
        let system = NativeCollectors.system()
        let frame = try sampler.sample(devices: devices, system: system, discoveryIssue: discoveryIssue)
        if !awaitingFollowup.isEmpty {
            followups.append((awaitingFollowup, frame))
            awaitingFollowup.removeAll(keepingCapacity: true)
        }
        if let pilot {
            if let issue = frame.issue {
                pilot.health.lastNativeFailure = frame.time
                pilot.health.nativeFailures += 1
                pilot.health.nativeIssue = String(issue.prefix(512))
            } else {
                pilot.health.nativeFailures = 0
                pilot.health.nativeIssue = nil
            }
        }
        pending.append(frame)
        if pending.count > 240 { pending.removeFirst() }
        if json { try emit(frame) }
        else if !quiet {
            print("\(Terminal.timestamp(frame.time)): processes \(frame.coverage.readable)/\(frame.coverage.listed), block intervals \(frame.block.count)")
        }

        var anomalies: [Anomaly] = []
        func anomaly(_ rule: Detection, block: BlockInterval? = nil, smart: Anomaly.SMARTTrigger? = nil,
                     process: ProcessContribution? = nil) -> Anomaly {
            let triggerStart = rule.periodStart ?? smart?.interval.start ?? block?.start ?? frame.intervalStart ?? frame.time
            let triggerEnd = rule.periodEnd ?? smart?.interval.end ?? frame.time
            // The window timeline already covers the lead-up, so keep only a few minutes here.
            let preceding = sampler.recent.filter { $0.time <= triggerStart && $0.time < triggerEnd }.suffix(6)
            let during = sampler.recent.filter { $0.mostlyInside(triggerStart, triggerEnd) }
            return Anomaly(id: UUID(), machine: history.machine, reason: rule.rule, trigger: block, smartTrigger: smart,
                           thresholdBytesPerSecond: rule.units == "bytes/second" ? rule.threshold : 0,
                           preceding: Array(preceding), triggering: frame, triggeringWindow: during,
                           detection: rule, process: process,
                           captureDisposition: automatic ? "See linked diagnostic result" : "Automatic diagnostics disabled",
                           smartCheckpoints: lastMeasurements.values.sorted { $0.device < $1.device })
        }
        for block in frame.block {
            for rule in detector.block(block, cadence: cadence) { anomalies.append(anomaly(rule, block: block)) }
        }
        let frameQualified = frame.sleepGap == false && (frame.elapsedSeconds ?? .infinity) <= Double(cadence) * 1.5
        if let rule = detector.swap(pages: frame.swapOutPages, qualified: frameQualified) { anomalies.append(anomaly(rule)) }
        for (process, rule) in detector.process(frame, cadence: cadence) {
            anomalies.append(anomaly(rule, process: process))
        }
        var firstInterval = false
        if start >= nextSMART {
            // Two polls make the first measured interval. Save it at once, so a new install shows numbers in minutes.
            polls += 1
            firstInterval = polls == 2
            var samples = measure(history, devices: devices, provider: provider, system: system,
                                  expectedInterval: Double(smartCadence))
            for index in samples.indices { samples[index].collectorSession = session }
            let smartOkay = StorageSample.completePoll(samples, expectedDevices: selected.count)
            if let pilot {
                if !smartOkay { pilot.health.lastSMARTFailure = frame.time }
                pilot.health.smartFailures = smartOkay ? 0 : pilot.health.smartFailures + 1
                pilot.health.smartIssue = smartOkay ? nil
                    : String((samples.compactMap(\.issue).first ?? "SMART counters unavailable").prefix(512))
            }
            buffered.append(contentsOf: samples)
            latestPollComplete = smartOkay
            nextSMART = nextTick(after: start, seconds: smartCadence, now: clock.now)
            // Evaluate rules now, while the native frames for this interval are still in memory.
            for sample in samples {
                lastMeasurements[sample.device] = sample
                guard let interval = precedingSMART[sample.device, default: SMARTWriteChain()].observe(sample)
                else { continue }
                for rule in detector.smart(interval, device: sample.device) {
                    anomalies.append(anomaly(rule, smart: .init(device: sample.device, interval: interval)))
                }
            }
        }
        // Save soon after an incident starts, so its evidence is readable while it still matters.
        let urgent = !anomalies.isEmpty && start >= lastPersistence.advanced(by: .seconds(PilotPolicy.urgentSeconds))
        // Commit after waking so status reflects post-wake samples without waiting a full batch.
        if start >= nextPersistence || woke || urgent || firstInterval {
            let samples = buffered
            let smartOkay = latestPollComplete ?? false
            buffered.removeAll(keepingCapacity: true)
            latestPollComplete = nil
            persistenceAttempted = true
            do {
                try commit(samples)
                if let pilot { pilot.health.persisted(native: frame.issue == nil, smart: smartOkay, now: pilot.now) }
            } catch {
                // Preserve the next endpoint delta but withhold its rate after lost polls.
                if !samples.isEmpty { session = UUID() }
                reportStorageError(error)
            }
            lastPersistence = start
            nextPersistence = start.advanced(by: .seconds(PilotPolicy.persistSeconds))
        }
        var capturedThisFrame = false
        for detected in anomalies {
            do {
                try history.record(detected)
                awaitingFollowup.append(detected.id)
                if json { try emit(detected) }
                else if !quiet { print("Recorded anomaly \(detected.id): \(detected.reason)") }
                guard automatic else { continue }
                if capturedThisFrame || cancellation.cancelled {
                    try history.recordIncident(Incident(anomalyID: detected.id,
                        disposition: cancellation.cancelled ? "Capture cancelled" : "Another rule from this frame already requested capture"))
                } else {
                    capturedThisFrame = true
                    let result = try capture(history, state: state, policy: capturePolicy, anomaly: detected.id,
                                             automatic: true, cancellation: cancellation)
                    if json { try emit(result) }
                    else if !quiet { describe(result) }
                }
            } catch { reportStorageError(error) }
        }
        if start >= nextPrune {
            do { try history.pruneDiagnostics() } catch { reportStorageError(error) }
            nextPrune = start.advanced(by: .seconds(3600))
        }
        if let pilot {
            if let storageError { pilot.health.persistenceFailed(storageError) }
            else if persistenceAttempted {
                pilot.health.persistenceFailures = 0
                pilot.health.persistenceIssue = nil
            }
            try pilot.checkStorage()
            let crossedWarning = priorStorageWarning != (pilot.health.storageBytes >= pilot.policy.storageWarning)
            if persistenceAttempted || storageError != nil || pilot.health.pausedReason != nil
                || priorNativeFailures != pilot.health.nativeFailures || crossedWarning || woke {
                try pilot.save()
            }
        }
        let work = start.duration(to: clock.now).components
        let milliseconds = Double(work.seconds) * 1000 + Double(work.attoseconds) / 1e15
        peakMilliseconds = max(peakMilliseconds, milliseconds)
        if milliseconds > 0 {
            let CPUmilliseconds = Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - CPU) / 1e6
            peakCPUPercent = max(peakCPUPercent, CPUmilliseconds / milliseconds * 100)
        }
        nextNative = nextTick(after: start, seconds: cadence, now: clock.now)
        iterations += 1
    }
    if !pending.isEmpty || !buffered.isEmpty || !followups.isEmpty {
        try flushFinalBatch(pilot, lastFrame: pending.last, smart: latestPollComplete ?? false, replaced: replaced) {
            try commit(buffered)
        }
    }
    try pilot?.finish()
    return (iterations, peakMilliseconds, peakCPUPercent, replaced)
}

func flushFinalBatch(_ pilot: PilotSession?, lastFrame: NativeFrame?, smart: Bool, replaced: Bool,
                     commit: () throws -> Void) throws {
    do {
        try commit()
        if let pilot {
            pilot.health.persisted(native: lastFrame != nil && lastFrame?.issue == nil, smart: smart, now: pilot.now)
        }
    } catch {
        pilot?.health.persistenceFailed(error.localizedDescription)
        try pilot?.finish()
        // A replaced Homebrew executable must still exit 75 to start its successor.
        guard replaced else { throw error }
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    }
}

/// If the Mac slept during an iteration, start a fresh cadence instead of sampling twice in a row.
func nextTick(after start: ContinuousClock.Instant, seconds: Int, now: ContinuousClock.Instant) -> ContinuousClock.Instant {
    let planned = start.advanced(by: .seconds(seconds))
    return planned > now ? planned : now.advanced(by: .seconds(seconds))
}

/// Device and inode of the file a path resolves to, following symlinks.
func fileIdentity(_ path: String) -> [Int64]? {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    return [Int64(info.st_dev), Int64(bitPattern: info.st_ino)]
}
