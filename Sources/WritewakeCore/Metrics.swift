import Foundation
import CoreFoundation

public struct WritewakeError: LocalizedError {
    public let detail: String
    public init(_ detail: String) { self.detail = detail }
    public var errorDescription: String? { detail }
}

public struct SMART: Codable, Equatable {
    public var counters: [String: String]
    public var passed: Bool?
    public var exitStatus: Int
    public var warnings: [String]
    public var model: String?
    public var firmware: String?
    public var capacity: UInt64?
    public var namespace: Int?
    public var timestamp: Date?

    public static func parse(_ data: Data, exitStatus: Int? = nil) throws -> SMART {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = root["smartctl"] as? [String: Any],
              let recordedStatus = command["exit_status"] as? Int,
              (0...255).contains(recordedStatus) else {
            throw WritewakeError("Invalid smartctl result")
        }
        if let exitStatus, exitStatus != recordedStatus {
            throw WritewakeError("smartctl process and JSON exit statuses differ")
        }
        let log = root["nvme_smart_health_information_log"] as? [String: Any] ?? [:]
        var counters: [String: String] = [:]
        for key in [
            "data_units_read", "data_units_written", "host_reads", "host_writes",
            "power_on_hours", "power_cycles", "percentage_used", "available_spare",
            "available_spare_threshold", "unsafe_shutdowns", "media_errors",
            "num_err_log_entries", "critical_warning", "controller_busy_time", "temperature"
        ] {
            if let value = exactInteger(log, key: key),
               let number = UInt128(value) {
                counters[key] = String(number)
            } else if key == "temperature", let value = exactInteger(log, key: key),
                      let number = Int64(value) {
                counters[key] = String(number)
            }
        }
        // Retain message severity without storing arbitrary provider text or device paths.
        var warnings = (command["messages"] as? [[String: Any]] ?? []).map {
            if let message = $0["string"] as? String,
               !counters.isEmpty,
               message.range(of: #"(?i)(?:read.{0,100}error information log.{0,60}failed|error information log.{0,60}(?:failed|unavailable))"#,
                             options: .regularExpression) != nil {
                return "smartctl reported that reading the NVMe error information log failed; health counters were available"
            }
            return switch $0["severity"] as? String {
            case "error": "smartctl reported an error"
            case "warning": "smartctl reported a warning"
            default: "smartctl reported an informational message"
            }
        }
        if recordedStatus & 1 != 0 { warnings.append("smartctl rejected the invocation") }
        if recordedStatus & 2 != 0 { warnings.append("smartctl could not open the device or skipped a low-power device") }
        if recordedStatus & 4 != 0 { warnings.append("At least one SMART command failed or data integrity check failed") }
        let health = root["smart_status"] as? [String: Any]
        let capacity = root["user_capacity"] as? [String: Any] ?? [:]
        let localTime = root["local_time"] as? [String: Any]
        return SMART(
            counters: counters, passed: bool(health?["passed"]), exitStatus: recordedStatus,
            warnings: warnings, model: root["model_name"] as? String,
            firmware: root["firmware_version"] as? String,
            capacity: exactInteger(capacity, key: "bytes").flatMap(UInt64.init),
            namespace: log["nsid"] as? Int,
            timestamp: (localTime?["time_t"] as? Int64).map { Date(timeIntervalSince1970: Double($0)) }
        )
    }

    public var lifetimeWriteBytes: String? { Self.bytes(counters["data_units_written"]) }

    static func bytes(_ units: String?) -> String? {
        guard let units, let number = UInt128(units) else { return nil }
        let result = number.multipliedReportingOverflow(by: 512_000)
        return result.overflow ? nil : String(result.partialValue)
    }

    private static func exactInteger(_ object: [String: Any], key: String) -> String? {
        if let value = object[key + "_s"] as? String { return value }
        guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }

    private static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}

public struct SystemMetrics: Codable {
    public var pageSize: UInt64
    public var memoryBytes: UInt64?
    public var swapTotal: UInt64?
    public var swapUsed: UInt64?
    public var swapFree: UInt64?
    public var vm: [String: UInt64]
    public var powerSource: String?
    public var batteryPercent: Int?
    public var os: String
    public var architecture: String
}

public struct StorageSample: Codable {
    public var collectorSession: UUID?
    public var machine: String
    public var device: String
    public var time: Date
    public var source: String
    public var boot: String?
    public var continuous: UInt64?
    public var awake: UInt64?
    public var smart: SMART?
    public var system: SystemMetrics?
    public var issue: String?
    public var expectedInterval: Double?
    public var hasWriteUnits: Bool { smart?.counters["data_units_written"].flatMap(UInt128.init) != nil }

    public static func completePoll(_ rows: [Self], expectedDevices: Int) -> Bool {
        expectedDevices > 0 && rows.count == expectedDevices &&
            Set(rows.map(\.device)).count == expectedDevices && rows.allSatisfy(\.hasWriteUnits)
    }

    public init(machine: String, device: String, time: Date, source: String,
                boot: String? = nil, continuous: UInt64? = nil, awake: UInt64? = nil,
                smart: SMART?, system: SystemMetrics? = nil, issue: String? = nil, expectedInterval: Double? = nil) {
        self.machine = machine
        self.device = device
        self.time = time
        self.source = source
        self.boot = boot
        self.continuous = continuous
        self.awake = awake
        self.smart = smart
        self.system = system
        self.issue = issue
        self.expectedInterval = expectedInterval
    }
}

/// Feed committed measurements in insertion order, one chain per machine and device.
/// Missing attempts invalidate the rate even when manual retries fit inside one cadence.
public struct SMARTWriteChain {
    private var anchor: StorageSample?
    private var missed = false
    private var lastCompanion: [String: UInt128] = [:]
    private var resets: Set<String> = []

    public init() {}

    public mutating func observe(_ sample: StorageSample) -> Interval? {
        guard sample.source == "live" else { return nil }
        if let anchor, anchor.machine != sample.machine || anchor.device != sample.device {
            self = SMARTWriteChain()
        }
        // A partial row can reveal a reset that has recovered by the next write endpoint.
        if let anchor, missed || !sample.hasWriteUnits {
            for key in ["host_writes", "data_units_read", "host_reads"] {
                guard let value = sample.smart?.counters[key].flatMap(UInt128.init) else { continue }
                let prior = lastCompanion[key] ?? anchor.smart?.counters[key].flatMap(UInt128.init)
                if let prior, value < prior { resets.insert(key) }
                lastCompanion[key] = value
            }
        }
        guard sample.hasWriteUnits else {
            if let ns = sample.smart?.namespace, let old = anchor?.smart?.namespace, old != ns {
                self = SMARTWriteChain()
            }
            missed = true
            return nil
        }
        defer {
            anchor = sample
            missed = false
            lastCompanion.removeAll(keepingCapacity: true)
            resets.removeAll(keepingCapacity: true)
        }
        guard let anchor else { return nil }
        return Interval(anchor, sample, missedWriteAttempt: missed, resets: resets)
    }
}

public struct Interval: Codable {
    public let start: Date
    public let end: Date
    public let wallSeconds: Double?
    public let awakeSeconds: Double?
    public let writeBytes: String?
    public let readBytes: String?
    public let writeCommands: String?
    public let readCommands: String?
    public let swapOutPages: UInt64?
    public let writeBytesPerSecond: Double?
    public let averageWriteCommandBytes: Double?
    public let flags: [String]
    static let minimumRateSeconds = 10.0

    public init?(_ previous: StorageSample, _ current: StorageSample, expectedSeconds: Double? = nil) {
        self.init(previous, current, expectedSeconds: expectedSeconds, missedWriteAttempt: false, resets: [])
    }

    fileprivate init?(_ previous: StorageSample, _ current: StorageSample, expectedSeconds: Double? = nil,
                      missedWriteAttempt: Bool, resets: Set<String>) {
        guard previous.machine == current.machine, previous.device == current.device,
              previous.source == "live", current.source == "live" else { return nil }
        start = previous.time
        end = current.time
        var flags: [String] = []
        let sameBoot = previous.boot != nil && previous.boot == current.boot
        let continuousSeconds = sameBoot ? Self.seconds(previous.continuous, current.continuous) : nil
        let active = Self.awakeDelta(previous, current)
        let utcElapsed = end.timeIntervalSince(start)
        if !sameBoot { flags.append("boot continuity unknown or changed") }
        if previous.collectorSession != current.collectorSession {
            flags.append("collector session changed")
        }
        if let continuousSeconds, active.map({ $0 > continuousSeconds + 2 }) ?? true {
            flags.append("awake time unavailable or inconsistent")
        }
        if let continuousSeconds, abs(continuousSeconds - utcElapsed) > 2 {
            flags.append("wall clock changed")
        }
        let expected = expectedSeconds ?? current.expectedInterval ?? 300
        if continuousSeconds.map({ $0 > expected * 1.5 }) ?? true {
            flags.append("sampling gap or unknown elapsed time")
        }
        // Two polls moments apart around a wake would turn a few megabytes into a huge rate.
        if let continuousSeconds, continuousSeconds < Self.minimumRateSeconds {
            flags.append("interval too short for a rate")
        }
        if let continuousSeconds, let active, continuousSeconds - active > 2 {
            flags.append("sleep gap")
        }
        if missedWriteAttempt { flags.append("intervening SMART write counter unavailable") }
        wallSeconds = continuousSeconds
        awakeSeconds = active
        func delta(_ key: String) -> String? {
            guard previous.smart?.namespace == current.smart?.namespace,
                  let before = previous.smart?.counters[key].flatMap(UInt128.init),
                  let after = current.smart?.counters[key].flatMap(UInt128.init) else { return nil }
            guard after >= before, !resets.contains(key) else {
                flags.append("counter decreased: " + key)
                return nil
            }
            return String(after - before)
        }
        writeBytes = SMART.bytes(delta("data_units_written"))
        readBytes = SMART.bytes(delta("data_units_read"))
        writeCommands = delta("host_writes")
        readCommands = delta("host_reads")
        swapOutPages = Self.swapDelta(previous, current)
        if flags.isEmpty, let writeBytes, let bytes = Double(writeBytes), let wallSeconds {
            writeBytesPerSecond = bytes / wallSeconds
        } else {
            writeBytesPerSecond = nil
        }
        if let writeBytes, let bytes = Double(writeBytes),
           let writeCommands, let commands = Double(writeCommands), commands > 0 {
            averageWriteCommandBytes = bytes / commands
        } else {
            averageWriteCommandBytes = nil
        }
        self.flags = flags
    }

    // These counters belong to the host, even when the endpoints came from different drives.
    static func awakeDelta(_ previous: StorageSample, _ current: StorageSample) -> Double? {
        guard previous.boot != nil, previous.boot == current.boot else { return nil }
        return seconds(previous.awake, current.awake)
    }

    static func swapDelta(_ previous: StorageSample, _ current: StorageSample) -> UInt64? {
        guard previous.boot != nil, previous.boot == current.boot, previous.system?.pageSize == current.system?.pageSize,
              let before = previous.system?.vm["swapouts"], let after = current.system?.vm["swapouts"], after >= before else { return nil }
        return after - before
    }

    private static func seconds(_ before: UInt64?, _ after: UInt64?) -> Double? {
        guard let before, let after, after > before else { return nil }
        return Double(after - before) / 1e9
    }
}
