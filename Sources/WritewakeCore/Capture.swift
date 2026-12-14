import Darwin
import Foundation

public struct CapturePolicy {
    public let duration: Int
    public let cooldown: Int
    public let dailyLimit: Int
    public let suppressOnBattery: Bool

    public init(duration: Int = 60, cooldown: Int = 900, dailyLimit: Int = 10,
                suppressOnBattery: Bool = false) throws {
        guard (1...300).contains(duration), (0...86400).contains(cooldown), (1...100).contains(dailyLimit) else {
            throw WritewakeError("Capture duration must be 1–300 seconds, cooldown 0–86400, and limit 1–100")
        }
        self.duration = duration
        self.cooldown = cooldown
        self.dailyLimit = dailyLimit
        self.suppressOnBattery = suppressOnBattery
    }

    func suppression(now: Date, attempts: [Date], paused: Bool, battery: Bool?) -> String? {
        if paused { return "Automatic diagnostics paused" }
        if suppressOnBattery, battery == true { return "Automatic diagnostics suppressed on battery" }
        if let last = attempts.max(), now.timeIntervalSince(last) < Double(cooldown) {
            return "Automatic diagnostic cooldown"
        }
        let utcDay = floor(now.timeIntervalSince1970 / 86400)
        if attempts.filter({ floor($0.timeIntervalSince1970 / 86400) == utcDay }).count >= dailyLimit {
            return "Automatic diagnostic daily limit"
        }
        return nil
    }
}

public struct TraceAssessment: Codable {
    public let execution: String
    public let collection: String
    public let parsing: String
    public let evidence: String
    public let outcome: String
    public let supportedLines: Int
    public let relevantLines: Int
    public let supportedFraction: Double?
}

public struct TraceRun: Codable {
    // Transport status remains available to readers of older incident records.
    public let status: String
    public let exitStatus: Int32?
    public let started: Date
    public let ended: Date
    public let summary: TraceSummary
    public let stderrCategory: String?
    public let assessment: TraceAssessment

    public init(status: String, exitStatus: Int32?, started: Date, ended: Date,
                summary: TraceSummary, stderrCategory: String? = nil) {
        self.status = status
        self.exitStatus = exitStatus
        self.started = started
        self.ended = ended
        self.summary = summary
        self.stderrCategory = stderrCategory
        let execution: String
        if status == "external-input" { execution = "external-input" }
        else if stderrCategory == "permission-denied", exitStatus != 0 { execution = "permission-denied" }
        else if exitStatus == 0 && ["completed", "drained-after-exit"].contains(status) { execution = "exited-zero" }
        else if exitStatus != nil { execution = "subprocess-failure" }
        else { execution = "no-exit-status" }
        let collection = status == "completed" || status == "external-input" ? "eof" : status
        let measuredEvents = max(0, summary.relevantLines - (summary.missingByteEvents
            ?? summary.groups.reduce(0) { $0 + $1.missingBytes }))
        let parsing: String
        if summary.lines == 0 { parsing = "empty" }
        else if summary.supportedLines == 0 { parsing = summary.unsupported > 0 ? "unsupported-format" : "parsing-failure" }
        else if summary.unsupported + summary.malformed > 0 { parsing = "partial" }
        else { parsing = "parsed" }
        let evidence: String
        if measuredEvents > 0 {
            evidence = parsing == "partial" || summary.overflowEvents > 0 || (summary.missingByteEvents ?? 0) > 0
                || (summary.unknownDeviceEvents ?? 0) > 0 || collection != "eof" || stderrCategory != nil
                ? "limited" : "usable"
        } else if summary.relevantLines > 0 { evidence = "events-without-bytes" }
        else { evidence = "none" }

        let outcome: String
        switch status {
        case "cancelled": outcome = "cancelled"
        case "timed-out": outcome = "timed-out"
        case "input-limit", "pipe-failed": outcome = measuredEvents > 0 ? "partial" : "collection-failure"
        case "trace-failed": outcome = execution
        case "drained-after-exit": outcome = measuredEvents > 0 ? "partial" : "collection-failure"
        default:
            if parsing == "unsupported-format" || parsing == "parsing-failure" { outcome = parsing }
            else if summary.relevantLines == 0 {
                outcome = parsing == "partial" || stderrCategory != nil ? "partial" : "no-relevant-activity"
            } else { outcome = evidence == "usable" ? "usable" : "partial" }
        }
        assessment = TraceAssessment(execution: execution, collection: collection, parsing: parsing,
                                     evidence: evidence, outcome: outcome, supportedLines: summary.supportedLines,
                                     relevantLines: summary.relevantLines,
                                     supportedFraction: summary.lines > 0 ? Double(summary.supportedLines) / Double(summary.lines) : nil)
    }

    private enum CodingKeys: String, CodingKey { case status, exitStatus, started, ended, summary, stderrCategory, assessment }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        self.init(status: try keys.decode(String.self, forKey: .status),
                  exitStatus: try keys.decodeIfPresent(Int32.self, forKey: .exitStatus),
                  started: try keys.decode(Date.self, forKey: .started),
                  ended: try keys.decode(Date.self, forKey: .ended),
                  summary: try keys.decode(TraceSummary.self, forKey: .summary),
                  stderrCategory: try keys.decodeIfPresent(String.self, forKey: .stderrCategory))
    }

    public var guidance: String? {
        switch assessment.outcome {
        case "permission-denied": return "Check sudo authorization for Apple's fs_usage in the same Terminal."
        case "unsupported-format", "parsing-failure": return "Collect masked operation frequencies with tools/trace-format-summary.awk."
        case "subprocess-failure": return "Check whether the system tracer is available and whether another tracer is active."
        case "timed-out": return "The tracer or its output did not finish by the deadline. Check whether fs_usage remains running."
        default: return nil
        }
    }
}

public struct CaptureSnapshot: Codable {
    public let time: Date
    public let frame: NativeFrame?
    public let system: SystemMetrics
    public let smart: [StorageSample]
    public let blockCounters: [Device]
    public let issues: [String]
    public let cumulativeLeaders: [CumulativeProcess]?

    public init(time: Date, frame: NativeFrame?, system: SystemMetrics, smart: [StorageSample],
                blockCounters: [Device], issues: [String] = [], cumulativeLeaders: [CumulativeProcess]? = nil) {
        self.time = time
        self.frame = frame
        self.system = system
        self.smart = smart
        self.blockCounters = blockCounters
        self.issues = issues
        self.cumulativeLeaders = cumulativeLeaders
    }
}

public struct Incident: Codable {
    public let id: UUID
    public let time: Date
    public let anomalyID: UUID?
    public let disposition: String
    public let before: CaptureSnapshot?
    public let after: CaptureSnapshot?
    public let trace: TraceRun?
    public let hostIntervals: [String: Interval]
    public let vmChanges: [String: UInt64]?
    public var logicalSwapOutBytes: String? {
        guard let pages = vmChanges?["swapouts"], let size = before?.system.pageSize else { return nil }
        return String(UInt128(pages) * UInt128(size))
    }
    public var swapUsedChangeBytes: String? {
        guard let start = before?.system.swapUsed, let end = after?.system.swapUsed else { return nil }
        return String(Int128(end) - Int128(start))
    }
    public var diagnosticOutcome: String {
        if let trace { return trace.assessment.outcome }
        if disposition == "Capture cancelled" { return "cancelled" }
        if disposition.hasPrefix("Trace unavailable") { return "collection-failure" }
        if disposition.hasPrefix("Capture started") { return "incomplete" }
        return "suppressed"
    }
    public let limitations: [String]

    public init(id: UUID = UUID(), time: Date = Date(), anomalyID: UUID?, disposition: String,
                before: CaptureSnapshot? = nil, after: CaptureSnapshot? = nil, trace: TraceRun? = nil) {
        self.id = id
        self.time = time
        self.anomalyID = anomalyID
        self.disposition = trace?.assessment.outcome ?? disposition
        self.before = before
        self.after = after
        self.trace = trace
        var intervals: [String: Interval] = [:]
        if let before, let after {
            for original in before.smart {
                if let next = after.smart.first(where: { $0.device == original.device }),
                   let value = Interval(original, next, expectedSeconds: max(1, after.time.timeIntervalSince(before.time))) {
                    intervals[original.device] = value
                }
            }
        }
        hostIntervals = intervals
        if let before, let after, let boot = before.frame?.bootIdentity, boot == after.frame?.bootIdentity,
           before.system.pageSize == after.system.pageSize {
            let keys = ["swapins", "swapouts", "pageins", "pageouts", "compressions", "decompressions"]
            vmChanges = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
                guard let value = before.system.vm[key], let end = after.system.vm[key], end >= value else { return nil }
                return (key, end - value)
            })
        } else { vmChanges = nil }
        limitations = [
            "Process counters are machine-wide and enumeration coverage is independent of byte attribution.",
            "SMART host traffic, block-driver I/O and trace byte totals measure different layers.",
            "Trace activity after a trigger does not establish its cause.",
            "Live trace process names and raw paths are withheld because tracing is system-wide.",
            "Trace operations with unknown device or byte count remain incomplete evidence.",
            "Logical swap activity can correlate with host writes. The counters do not establish exact physical attribution."
        ] + (trace?.status == "external-input"
             ? ["External input timestamps and provenance are unverified. The paired snapshots bracket ingestion."] : [])
    }

    private enum CodingKeys: String, CodingKey {
        case id, time, anomalyID, disposition, before, after, trace, hostIntervals, vmChanges, limitations
        case logicalSwapOutBytes, swapUsedChangeBytes, diagnosticOutcome
    }

    public init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        id = try keys.decode(UUID.self, forKey: .id)
        time = try keys.decode(Date.self, forKey: .time)
        anomalyID = try keys.decodeIfPresent(UUID.self, forKey: .anomalyID)
        before = try keys.decodeIfPresent(CaptureSnapshot.self, forKey: .before)
        after = try keys.decodeIfPresent(CaptureSnapshot.self, forKey: .after)
        trace = try keys.decodeIfPresent(TraceRun.self, forKey: .trace)
        disposition = try trace?.assessment.outcome ?? keys.decode(String.self, forKey: .disposition)
        hostIntervals = try keys.decode([String: Interval].self, forKey: .hostIntervals)
        vmChanges = try keys.decodeIfPresent([String: UInt64].self, forKey: .vmChanges)
        limitations = try keys.decode([String].self, forKey: .limitations)
    }

    public func encode(to encoder: Encoder) throws {
        var keys = encoder.container(keyedBy: CodingKeys.self)
        try keys.encode(id, forKey: .id)
        try keys.encode(time, forKey: .time)
        try keys.encodeIfPresent(anomalyID, forKey: .anomalyID)
        try keys.encode(disposition, forKey: .disposition)
        try keys.encode(diagnosticOutcome, forKey: .diagnosticOutcome)
        try keys.encodeIfPresent(before, forKey: .before)
        try keys.encodeIfPresent(after, forKey: .after)
        try keys.encodeIfPresent(trace, forKey: .trace)
        try keys.encode(hostIntervals, forKey: .hostIntervals)
        try keys.encodeIfPresent(vmChanges, forKey: .vmChanges)
        try keys.encode(limitations, forKey: .limitations)
        try keys.encodeIfPresent(logicalSwapOutBytes, forKey: .logicalSwapOutBytes)
        try keys.encodeIfPresent(swapUsedChangeBytes, forKey: .swapUsedChangeBytes)
    }

}

public final class CaptureCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private let wake = DispatchSemaphore(value: 0)
    public init() {}
    public func cancel() {
        lock.withLock { value = true }
        wake.signal()
    }
    public func wait(seconds: Double) {
        if seconds > 0, !cancelled { _ = wake.wait(timeout: .now() + seconds) }
    }
    public var cancelled: Bool { lock.withLock { value } }
}

public enum TraceCapture {
    static let sudo = "/usr/bin/sudo"
    static let tracer = "/usr/bin/fs_usage"

    static func arguments(duration: Int) throws -> [String] {
        guard (1...300).contains(duration) else { throw WritewakeError("Invalid capture duration") }
        return ["-n", "--", tracer, "-w", "-f", "diskio", "-t", String(duration)]
    }

    public static func run(duration: Int, devices: Set<String>, cancellation: CaptureCancellation) throws -> TraceRun {
        guard getuid() == geteuid(), getuid() != 0,
              trusted(sudo), trusted(tracer) else {
            throw WritewakeError("Capture requires a regular user and root-owned system executables")
        }
        return try collect(executable: sudo, arguments: arguments(duration: duration), devices: devices,
                           deadlineSeconds: Double(duration) + 5, cancellation: cancellation)
    }

    static func trusted(_ path: String) -> Bool {
        var current = path
        var expectedType = S_IFREG
        while true {
            var info = stat()
            guard lstat(current, &info) == 0, info.st_uid == 0,
                  info.st_mode & S_IFMT == expectedType, info.st_mode & 0o022 == 0 else { return false }
            if current == "/" { return true }
            current = (current as NSString).deletingLastPathComponent
            expectedType = S_IFDIR
        }
    }

    static func collect(executable: String, arguments: [String], devices: Set<String>,
                        deadlineSeconds: Double, cancellation: CaptureCancellation) throws -> TraceRun {
        let process = Process()
        let pipe = Pipe()
        let errors = Pipe()
        let input = pipe.fileHandleForReading
        let errorFD = errors.fileHandleForReading.fileDescriptor
        defer { try? errors.fileHandleForReading.close() }
        guard fcntl(errorFD, F_SETFL, O_NONBLOCK) != -1 else {
            throw WritewakeError("Could not configure trace error pipe")
        }
        let fd = input.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw WritewakeError("Could not configure trace pipe") }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = errors
        defer { try? input.close() }

        let started = Date()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(deadlineSeconds))
        var stream = TraceStream(devices: devices, redactProcess: true)
        if cancellation.cancelled {
            return TraceRun(status: "cancelled", exitStatus: nil, started: started, ended: Date(), summary: stream.finish())
        }
        try process.run()
        defer {
            if process.isRunning {
                // sudo forwards TERM to the running system trace. fs_usage also has its own fixed deadline.
                process.terminate()
                let grace = clock.now.advanced(by: .seconds(1))
                while process.isRunning, clock.now < grace { usleep(20_000) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
        }

        return read(fd: fd, stderrFD: errorFD, started: started, deadline: deadline, cancellation: cancellation,
                    stream: stream, childExit: {
            guard !process.isRunning else { return nil }
            return (process.terminationReason == .exit && process.terminationStatus == 0
                    ? "completed" : "trace-failed", process.terminationStatus)
        })
    }

    public static func readStandardInput(duration: Int, devices: Set<String>,
                                         cancellation: CaptureCancellation) throws -> TraceRun {
        _ = try arguments(duration: duration)
        let fd = STDIN_FILENO
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else {
            throw WritewakeError("Could not configure trace input")
        }
        defer { _ = fcntl(fd, F_SETFL, flags) }
        return read(fd: fd, started: Date(), deadline: .now.advanced(by: .seconds(duration + 5)),
                    cancellation: cancellation, stream: TraceStream(devices: devices, redactProcess: true))
    }

    private static func read(fd: Int32, stderrFD: Int32? = nil, started: Date, deadline: ContinuousClock.Instant,
                             cancellation: CaptureCancellation, stream initialStream: TraceStream,
                             childExit: (() -> (String, Int32)?)? = nil) -> TraceRun {
        var stream = initialStream
        var chunk = [UInt8](repeating: 0, count: 8192)
        var bytes = 0
        var status = "completed"
        var exitStatus: Int32?
        var stderr = Data()
        var sawChildExit = false
        func drainErrors() {
            guard let stderrFD else { return }
            for _ in 0..<4 {
                let count = Darwin.read(stderrFD, &chunk, chunk.count)
                if count <= 0 { break }
                let retained = min(count, 8192 - stderr.count)
                if retained > 0 { stderr.append(contentsOf: chunk.prefix(retained)) }
            }
        }
        while true {
            drainErrors()
            if cancellation.cancelled { status = "cancelled"; break }
            if ContinuousClock.now >= deadline {
                status = "timed-out"
                exitStatus = childExit?()?.1
                break
            }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count > 0 {
                bytes += count
                if bytes > 128 * 1024 * 1024 { status = "input-limit"; break }
                stream.consume(chunk.prefix(count))
            } else if count == 0 && childExit == nil {
                status = "external-input"
                break
            } else if (count == 0 || errno == EAGAIN), let result = childExit?() {
                if count == 0 || sawChildExit {
                    status = count < 0 && result.0 == "completed" ? "drained-after-exit" : result.0
                    exitStatus = result.1
                    break
                }
                // Re-read once after observing exit. The child may have written after the last empty read.
                sawChildExit = true
            } else if count < 0 && errno != EAGAIN && errno != EINTR {
                status = "pipe-failed"
                break
            } else {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if count == 0 { usleep(1000) } else { _ = poll(&descriptor, 1, 50) }
            }
        }
        drainErrors()
        return TraceRun(status: status, exitStatus: exitStatus, started: started, ended: Date(), summary: stream.finish(),
                        stderrCategory: classifyStderr(stderr))
    }

    static func classifyStderr(_ data: Data) -> String? {
        guard !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self).lowercased()
        if ["a password is required", "must be run as root", "not allowed to execute",
            "not in the sudoers", "permission denied", "operation not permitted", "a terminal is required"]
            .contains(where: text.contains) { return "permission-denied" }
        return "stderr-present"
    }
}

public struct IncidentReference: Codable {
    public let id: UUID
    public let time: Date
    public let disposition: String
}
