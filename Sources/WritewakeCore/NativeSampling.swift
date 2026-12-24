import CProcess
import Darwin
import Foundation

public struct ProcessCoverage: Codable {
    public var listed = 0
    public var readable = 0
    public var deniedSystem = 0
    public var deniedOtherUser = 0
    public var deniedCurrentUser = 0
    public var deniedUnknownOwner = 0
    public var disappeared = 0
    public var otherFailures = 0
    public var truncated = false
    public var comparable = 0
    public var withoutPriorSnapshot = 0
    public var counterResets = 0
    public var firstSeen: Int? = nil
    public var newlyReadable: Int? = nil
    public var pidReused: Int? = nil
    public var noLongerListed: Int? = nil
    public var becameUnavailable: Int? = nil
    public var readableByOwnership: [String: Int]? = nil
    /// Processes that started inside the interval, counted from their first byte.
    public var startedInside: Int? = nil
}

public struct ProcessContribution: Codable {
    public let pid: Int32
    public let start: UInt64
    public let name: String?
    public let application: String?
    public let readBytes: UInt64
    public let writtenBytes: UInt64
    public let residentBytes: UInt64
    public let footprintBytes: UInt64
    public var bundleIdentifier: String? = nil
    public var parentPID: Int32? = nil
    public var ownership: String? = nil
}

public struct BlockInterval: Codable {
    public let device: String
    public let start: Date
    public let end: Date
    public let elapsedSeconds: Double
    public let bytesRead: UInt64?
    public let bytesWritten: UInt64?
    public let readOperations: UInt64?
    public let writeOperations: UInt64?
    public let sleepGap: Bool
    public var issue: String? = nil

    func qualifies(cadence: Int) -> Bool {
        !sleepGap && elapsedSeconds > 0 && elapsedSeconds <= Double(cadence) * 1.5
            && abs(end.timeIntervalSince(start) - elapsedSeconds) <= 2 && bytesWritten != nil
    }
}

public struct NativeFrame: Codable {
    public let time: Date
    public var intervalStart: Date? = nil
    public let coverage: ProcessCoverage
    public let observedProcessWriteBytes: String
    public let processes: [ProcessContribution]
    public let block: [BlockInterval]
    public var bootIdentity: String? = nil
    public var elapsedSeconds: Double? = nil
    public var sleepGap: Bool? = nil
    public var swapOutPages: UInt64? = nil
    public var observedProcessReadBytes: String? = nil
    public var issue: String? = nil
    public var connectedDevices: [String]? = nil
    public var disconnectedDevices: [String]? = nil
    public var blockUnavailable: [String]? = nil
    public var awakeSeconds: Double? = nil
    /// Writers as macOS groups them, including system services and exited helpers.
    public var sources: [ActivitySource]? = nil
    public var attributedWriteBytes: UInt64? = nil

    /// SMART polls land moments after the frame beside them, so compare midpoints, not edges.
    public func mostlyInside(_ start: Date, _ end: Date) -> Bool {
        guard let intervalStart, intervalStart < time else { return false }
        let middle = intervalStart.addingTimeInterval(time.timeIntervalSince(intervalStart) / 2)
        return middle >= start && middle <= end
    }
}

public struct Anomaly: Codable {
    public let id: UUID
    public let machine: String
    public let reason: String
    public let trigger: BlockInterval?
    public let smartTrigger: SMARTTrigger?
    public var end: Date { triggering.time }
    /// When the measured condition ended. Before 0.2, `end` could trail an SSD counter rule by minutes.
    public var observed: Date { detection?.periodEnd ?? smartTrigger?.interval.end ?? triggering.time }

    public struct SMARTTrigger: Codable {
        public let device: String
        public let interval: Interval

        public init(device: String, interval: Interval) {
            self.device = device
            self.interval = interval
        }
    }
    public let thresholdBytesPerSecond: Double
    public let preceding: [NativeFrame]
    public let triggering: NativeFrame
    public let triggeringWindow: [NativeFrame]?
    public let detection: Detection?
    public let process: ProcessContribution?
    public let captureDisposition: String?
    public let smartCheckpoints: [StorageSample]?

    public init(id: UUID, machine: String, reason: String, trigger: BlockInterval? = nil,
                smartTrigger: SMARTTrigger? = nil, thresholdBytesPerSecond: Double, preceding: [NativeFrame], triggering: NativeFrame, triggeringWindow: [NativeFrame]? = nil,
                detection: Detection? = nil, process: ProcessContribution? = nil, captureDisposition: String? = nil,
                smartCheckpoints: [StorageSample]? = nil) {
        self.id = id
        self.machine = machine
        self.reason = reason
        self.trigger = trigger
        self.smartTrigger = smartTrigger
        self.thresholdBytesPerSecond = thresholdBytesPerSecond
        self.preceding = preceding
        self.triggering = triggering
        self.triggeringWindow = triggeringWindow
        self.detection = detection
        self.process = process
        self.captureDisposition = captureDisposition
        self.smartCheckpoints = smartCheckpoints
    }

}

public struct CollectorResources: Codable {
    public let processDiskWriteBytes: UInt64?
    public let packageWakeups: UInt64?
    public let interruptWakeups: UInt64?
    public let peakResidentBytes: Int?
    public let processCPUSeconds: Double
    public let childCPUSeconds: Double?
    public let elapsedSeconds: Double
    public let nativeSamples: Int
    public let residentBytes: UInt64?
    public let peakIterationMilliseconds: Double?
    public let peakIterationCPUPercent: Double?

    public static func current(elapsedSeconds: Double, nativeSamples: Int,
                               peakIterationMilliseconds: Double? = nil, peakIterationCPUPercent: Double? = nil) -> Self {
        var usage = writewake_usage()
        let nativeAvailable = writewake_usage_for_pid(getpid(), &usage) == 0
        var process = rusage()
        let processAvailable = getrusage(RUSAGE_SELF, &process) == 0
        var children = rusage()
        func seconds(_ value: timeval) -> Double { Double(value.tv_sec) + Double(value.tv_usec) / 1e6 }
        let childCPU = getrusage(RUSAGE_CHILDREN, &children) == 0
            ? seconds(children.ru_utime) + seconds(children.ru_stime) : nil
        return Self(processDiskWriteBytes: nativeAvailable ? usage.written_bytes : nil,
                    packageWakeups: nativeAvailable ? usage.package_wakeups : nil,
                    interruptWakeups: nativeAvailable ? usage.interrupt_wakeups : nil,
                    peakResidentBytes: processAvailable ? process.ru_maxrss : nil,
                    processCPUSeconds: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)) / 1e9,
                    childCPUSeconds: childCPU, elapsedSeconds: elapsedSeconds, nativeSamples: nativeSamples,
                    residentBytes: nativeAvailable ? usage.resident : nil,
                    peakIterationMilliseconds: peakIterationMilliseconds, peakIterationCPUPercent: peakIterationCPUPercent)
    }
}

public final class NativeSampler {
    struct Identity: Hashable {
        let pid: Int32
        let start: UInt64
    }

    struct Lifecycle: Equatable {
        var firstSeen = 0
        var newlyReadable = 0
        var reused = 0
        var noLongerListed: Int?
        var unavailable = 0

        init(previous: [Int32: UInt64], listedBefore: Set<Int32>, current: [Int32: UInt64],
             listedNow: Set<Int32>, complete: Bool) {
            noLongerListed = complete ? listedBefore.subtracting(listedNow).count : nil
            unavailable = previous.keys.filter { listedNow.contains($0) && current[$0] == nil }.count
            for (pid, start) in current where previous[pid] != start {
                if previous[pid] != nil { reused += 1 }
                else if listedBefore.contains(pid) { newlyReadable += 1 }
                else { firstSeen += 1 }
            }
        }
    }

    private struct Metadata {
        let name: String?
        let application: String?
        var bundle: String? = nil
        var parent: Int32? = nil
        var ownership: String? = nil
        var executable: String? = nil
        var visible = false
    }

    private var pids = [pid_t](repeating: 0, count: 16_384)
    private var previous: [Identity: writewake_usage] = [:]
    private var metadata: [Identity: Metadata] = [:]
    private var previouslyListed: Set<Int32> = []
    private var lastSwapOutPages: UInt64?
    private var history: FrameHistory
    private let bootIdentity = NativeCollectors.bootIdentity()
    private var previousDevices: [String: Device] = [:]
    private var lastTime: Date?
    private var lastContinuous: UInt64?
    private var lastAwake: UInt64?
    private var lastTick: UInt64?
    private let sources = SourceSampler()
    public var recent: [NativeFrame] { history.frames }

    public init(historySeconds: Int = 900) { history = FrameHistory(seconds: historySeconds) }

    public func sample(devices: [Device], system: SystemMetrics? = nil, ownershipBreakdown: Bool = false,
                       discoveryIssue: String? = nil) throws -> NativeFrame {
        let now = Date()
        let continuous = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        // Process start times use the same clock as mach_absolute_time.
        let tick = mach_absolute_time()
        let count = pids.withUnsafeMutableBufferPointer { writewake_pids($0.baseAddress, Int32($0.count)) }
        let listed = Set(pids.prefix(max(0, min(Int(count), pids.count))).filter { $0 > 0 })
        var coverage = ProcessCoverage()
        coverage.truncated = Int(count) >= pids.count
        coverage.startedInside = 0
        if ownershipBreakdown { coverage.readableByOwnership = [:] }
        var current: [Identity: writewake_usage] = [:]
        var currentMetadata: [Identity: Metadata] = [:]
        var rows: [ProcessContribution] = []
        for pid in listed {
            coverage.listed += 1
            var usage = writewake_usage()
            switch writewake_usage_for_pid(pid, &usage) {
            case 0: coverage.readable += 1
            case EPERM, EACCES:
                var uid: uid_t = 0
                if writewake_process_owner(pid, &uid) != 0 { coverage.deniedUnknownOwner += 1 }
                else if uid == 0 { coverage.deniedSystem += 1 }
                else if uid == getuid() { coverage.deniedCurrentUser += 1 }
                else { coverage.deniedOtherUser += 1 }
                continue
            case ESRCH: coverage.disappeared += 1; continue
            default: coverage.otherFailures += 1; continue
            }
            if ownershipBreakdown {
                coverage.readableByOwnership?[Self.owner(pid).category ?? "unknown", default: 0] += 1
            }
            let identity = Identity(pid: pid, start: usage.start)
            current[identity] = usage
            if let cached = metadata[identity] { currentMetadata[identity] = cached }
            let old: writewake_usage
            if let prior = previous[identity] { old = prior }
            else {
                coverage.withoutPriorSnapshot += 1
                // A process that started after the last sample wrote everything inside this interval.
                guard let lastTick, usage.start > lastTick else { continue }
                coverage.startedInside? += 1
                old = writewake_usage()
            }
            guard let written = Self.delta(old.written_bytes, usage.written_bytes),
                  let read = Self.delta(old.read_bytes, usage.read_bytes) else {
                coverage.counterResets += 1
                continue
            }
            if previous[identity] != nil { coverage.comparable += 1 }
            guard written != 0 || read != 0 else { continue }
            rows.append(ProcessContribution(pid: pid, start: usage.start, name: nil, application: nil,
                                            readBytes: read, writtenBytes: written,
                                            residentBytes: usage.resident, footprintBytes: usage.footprint))
        }
        let lifecycle = Lifecycle(previous: Dictionary(uniqueKeysWithValues: previous.keys.map { ($0.pid, $0.start) }),
                                  listedBefore: previouslyListed,
                                  current: Dictionary(uniqueKeysWithValues: current.keys.map { ($0.pid, $0.start) }),
                                  listedNow: listed, complete: count > 0 && !coverage.truncated)
        coverage.firstSeen = lifecycle.firstSeen
        coverage.newlyReadable = lifecycle.newlyReadable
        coverage.pidReused = lifecycle.reused
        coverage.noLongerListed = lifecycle.noLongerListed
        coverage.becameUnavailable = lifecycle.unavailable
        previouslyListed = listed

        let sorted = rows.sorted {
            if $0.writtenBytes != $1.writtenBytes { return $0.writtenBytes > $1.writtenBytes }
            if $0.readBytes != $1.readBytes { return $0.readBytes > $1.readBytes }
            return $0.pid < $1.pid
        }
        var top: [ProcessContribution] = []
        for row in sorted where top.count < 20 {
            let identity = Identity(pid: row.pid, start: row.start)
            let info = Self.info(identity, cached: currentMetadata[identity])
            currentMetadata[identity] = info
            guard info.visible else { continue }
            top.append(ProcessContribution(pid: row.pid, start: row.start, name: info.name,
                                           application: info.application, readBytes: row.readBytes,
                                           writtenBytes: row.writtenBytes, residentBytes: row.residentBytes,
                                           footprintBytes: row.footprintBytes, bundleIdentifier: info.bundle,
                                           parentPID: info.parent, ownership: info.ownership))
        }
        let groups = Dictionary(grouping: devices.filter(\.monitored), by: \.id)
        var currentDevices: [String: Device] = [:]
        for (id, candidates) in groups {
            if let id, candidates.count == 1, let device = candidates.first { currentDevices[id] = device }
        }
        var block: [BlockInterval] = []
        let connected = currentDevices.keys.filter { previousDevices[$0] == nil }.sorted()
        let disconnected = previousDevices.keys.filter { currentDevices[$0] == nil }.sorted()
        if let lastTime, let lastContinuous, let lastAwake, continuous > lastContinuous, awake >= lastAwake {
            let elapsed = Double(continuous - lastContinuous) / 1e9
            let active = Double(awake - lastAwake) / 1e9
            for (id, device) in currentDevices.sorted(by: { $0.key < $1.key }) {
                guard let old = previousDevices[id],
                      let interval = Self.blockInterval(previous: old, current: device, start: lastTime, end: now,
                                                        elapsed: elapsed, active: active) else { continue }
                block.append(interval)
            }
        }
        let elapsed = lastContinuous.flatMap { Self.delta($0, continuous) }.map { Double($0) / 1e9 }
        let active = lastAwake.flatMap { Self.delta($0, awake) }.map { Double($0) / 1e9 }
        let slept = elapsed.flatMap { elapsed in active.map { elapsed - $0 > 2 } }
        let swap = system?.vm["swapouts"]
        let swapDelta = Self.delta(lastSwapOutPages, swap)
        lastSwapOutPages = swap
        let intervalStart = lastTime
        previous = current
        metadata = currentMetadata
        previousDevices = currentDevices
        lastTime = now
        lastContinuous = continuous
        lastAwake = awake
        lastTick = tick
        let attribution = sources.sample(pids: listed)
        let frame = NativeFrame(time: now, intervalStart: intervalStart, coverage: coverage,
                                observedProcessWriteBytes: String(rows.reduce(UInt128(0)) { $0 + UInt128($1.writtenBytes) }),
                                processes: top, block: block, bootIdentity: bootIdentity, elapsedSeconds: elapsed,
                                sleepGap: slept, swapOutPages: swapDelta,
                                observedProcessReadBytes: String(rows.reduce(UInt128(0)) { $0 + UInt128($1.readBytes) }),
                                issue: count <= 0 ? "Process enumeration failed" : discoveryIssue,
                                connectedDevices: connected, disconnectedDevices: discoveryIssue == nil ? disconnected : nil,
                                blockUnavailable: currentDevices.keys.filter { id in
                                    !block.contains(where: { $0.device == id && $0.bytesWritten != nil })
                                }.sorted(), awakeSeconds: active,
                                sources: attribution?.sources, attributedWriteBytes: attribution?.total)
        history.append(frame, at: continuous)
        return frame
    }

    public func currentLeaders() -> [CumulativeProcess] {
        let sorted = previous.sorted {
            if $0.value.written_bytes != $1.value.written_bytes { return $0.value.written_bytes > $1.value.written_bytes }
            return $0.key.pid < $1.key.pid
        }
        var result: [CumulativeProcess] = []
        for (id, counters) in sorted where result.count < 20 {
            let process = Self.info(id, cached: metadata[id])
            guard process.visible else { continue }
            result.append(CumulativeProcess(pid: id.pid, start: id.start, name: process.name, bundle: process.bundle,
                                            ownership: process.ownership, readBytes: counters.read_bytes,
                                            writtenBytes: counters.written_bytes))
        }
        return result
    }

    static func blockInterval(previous: Device, current: Device, start: Date, end: Date,
                              elapsed: Double, active: Double) -> BlockInterval? {
        guard let id = current.id, id == previous.id, elapsed > 0,
              let generation = previous.registryGeneration, generation == current.registryGeneration,
              let before = previous.block, let after = current.block else { return nil }
        return BlockInterval(device: id, start: start, end: end, elapsedSeconds: elapsed,
                             bytesRead: delta(before.bytesRead, after.bytesRead),
                             bytesWritten: delta(before.bytesWritten, after.bytesWritten),
                             readOperations: delta(before.readOperations, after.readOperations),
                             writeOperations: delta(before.writeOperations, after.writeOperations),
                             sleepGap: elapsed - active > 2,
                             issue: delta(before.bytesWritten, after.bytesWritten) == nil
                                ? "Write counter reset or unavailable" : nil)
    }

    private static func delta(_ before: UInt64?, _ after: UInt64?) -> UInt64? {
        guard let before, let after, after >= before else { return nil }
        return after - before
    }

    private static func owner(_ pid: pid_t) -> (uid: uid_t?, category: String?) {
        var uid: uid_t = 0
        guard writewake_process_owner(pid, &uid) == 0 else { return (nil, nil) }
        return (uid, uid == 0 ? "system" : uid == getuid() ? "current-user" : "other-user")
    }

    private static func info(_ identity: Identity, cached: Metadata? = nil) -> Metadata {
        let owner = owner(identity.pid)
        guard owner.uid == getuid() else { return Metadata(name: nil, application: nil, ownership: owner.category) }
        var path = [CChar](repeating: 0, count: 4096)
        var name = [CChar](repeating: 0, count: 256)
        // The elevated comparison probe never resolves paths or loads bundle metadata.
        let pathCount = getuid() == 0 ? 0 : writewake_process_path(identity.pid, &path, UInt32(path.count))
        let nameCount = writewake_process_name(identity.pid, &name, UInt32(name.count))
        var confirm = writewake_usage()
        guard writewake_usage_for_pid(identity.pid, &confirm) == 0, confirm.start == identity.start else {
            return Metadata(name: nil, application: nil)
        }
        func decode(_ buffer: [CChar]) -> String {
            String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        }
        var parent: pid_t = 0
        let parentAvailable = writewake_process_parent(identity.pid, &parent) == 0 && parent > 0
            && Self.owner(parent).uid == getuid()
        guard writewake_usage_for_pid(identity.pid, &confirm) == 0, confirm.start == identity.start,
              Self.owner(identity.pid).uid == getuid() else { return Metadata(name: nil, application: nil) }
        let executable = pathCount > 0 ? decode(path) : nil
        let app = executable.flatMap(applicationBundle)
        let bundle = cached?.executable == executable && cached?.visible == true
            ? cached?.bundle : app.flatMap { Bundle(url: $0.url)?.bundleIdentifier }
        return Metadata(name: nameCount > 0 ? decode(name) : nil, application: app?.name,
                        bundle: bundle, parent: parentAvailable ? parent : nil, ownership: owner.category,
                        executable: executable, visible: true)
    }

    static func applicationBundle(in path: String) -> (name: String, url: URL)? {
        guard path.hasPrefix("/") else { return nil }
        let parts = path.split(separator: "/")
        guard let index = parts.firstIndex(where: { $0.hasSuffix(".app") && $0.count > 4 }),
              parts.count > index + 1, parts[index + 1] == "Contents" else { return nil }
        return (String(parts[index].dropLast(4)), URL(fileURLWithPath: "/" + parts[...index].joined(separator: "/")))
    }

}

public struct CumulativeProcess: Codable {
    public let pid: Int32
    public let start: UInt64
    public let name: String?
    public let bundle: String?
    public let ownership: String?
    public let readBytes: UInt64
    public let writtenBytes: UInt64
}

struct FrameHistory {
    private let duration: UInt64
    private var entries: [(UInt64, NativeFrame)] = []

    init(seconds: Int) { duration = UInt64(max(60, min(3600, seconds))) * 1_000_000_000 }
    var frames: [NativeFrame] { entries.map(\.1) }

    mutating func append(_ frame: NativeFrame, at tick: UInt64) {
        if let last = entries.last, tick < last.0 { entries.removeAll(keepingCapacity: true) }
        entries.append((tick, frame))
        while entries.count > 240 || (entries.first.map { tick - $0.0 > duration } ?? false) {
            entries.removeFirst()
        }
    }
}

public struct NativeWindow: Codable {
    public var collectorSession: UUID?
    public let start: Date
    public let end: Date
    public let frames: Int
    public let latestCoverage: ProcessCoverage
    public let bootIdentity: String?
    public let qualifiedBlockDevices: [String]?
    public let observedProcessWriteBytes: String
    public let contributors: [Contributor]
    public let activity: WindowActivity?

    public struct Contributor: Codable {
        public let pid: Int32
        public let start: UInt64
        public let name: String?
        public let application: String?
        public let observedReadBytes: String
        public let observedWriteBytes: String
        public var bundleIdentifier: String? = nil
        public var ownership: String? = nil
    }

    public init?(_ frames: [NativeFrame]) {
        self.init(frames, cadence: 30)
    }

    public init?(_ frames: [NativeFrame], cadence: Int, counters: [String: UInt64]? = nil) {
        guard let first = frames.first, let last = frames.last else { return nil }
        struct Identity: Hashable { let pid: Int32; let start: UInt64 }
        struct Totals { var reads: UInt128; var writes: UInt128; var latest: ProcessContribution }
        var totals: [Identity: Totals] = [:]
        var observed: UInt128 = 0
        for frame in frames {
            observed += UInt128(frame.observedProcessWriteBytes) ?? 0
            for row in frame.processes {
                let id = Identity(pid: row.pid, start: row.start)
                var total = totals[id] ?? Totals(reads: 0, writes: 0, latest: row)
                total.reads += UInt128(row.readBytes)
                total.writes += UInt128(row.writtenBytes)
                total.latest = row
                totals[id] = total
            }
        }
        start = first.intervalStart ?? first.time
        end = last.time
        self.frames = frames.count
        latestCoverage = last.coverage
        bootIdentity = last.bootIdentity
        // Status describes the most recent frame, not the entire persistence batch.
        qualifiedBlockDevices = last.block.filter { $0.qualifies(cadence: cadence) }.map(\.device)
        observedProcessWriteBytes = String(observed)
        contributors = totals.values.sorted {
            if $0.writes != $1.writes { return $0.writes > $1.writes }
            if $0.reads != $1.reads { return $0.reads > $1.reads }
            return ($0.latest.pid, $0.latest.start) < ($1.latest.pid, $1.latest.start)
        }.prefix(20).map {
            Contributor(pid: $0.latest.pid, start: $0.latest.start,
                        name: $0.latest.name, application: $0.latest.application,
                        observedReadBytes: String($0.reads), observedWriteBytes: String($0.writes),
                        bundleIdentifier: $0.latest.bundleIdentifier, ownership: $0.latest.ownership)
        }
        activity = WindowActivity(frames, start: start, counters: counters)
    }
}
