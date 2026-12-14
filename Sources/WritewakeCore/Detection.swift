import Foundation

public enum MeasurementLayer: String, Codable, Hashable {
    case block, smart, vm, process
}

public struct DetectionPolicy {
    public let blockRate: Double
    public let blockMinimumBytes: UInt64
    public let sustainedRate: Double
    public let sustainedCount: Int
    public let smartRate: Double

    public init(blockRate: Double = 40e9 / 3600, blockMinimumBytes: UInt64 = 64_000_000,
                sustainedRate: Double = 20e9 / 3600, sustainedCount: Int = 3,
                smartRate: Double = 20e9 / 3600) throws {
        guard [blockRate, sustainedRate, smartRate].allSatisfy({ $0.isFinite && $0 > 0 }),
              blockMinimumBytes > 0, (2...60).contains(sustainedCount) else {
            throw WritewakeError("Detection thresholds must be positive and sustained count must be 2–60")
        }
        self.blockRate = blockRate
        self.blockMinimumBytes = blockMinimumBytes
        self.sustainedRate = sustainedRate
        self.sustainedCount = sustainedCount
        self.smartRate = smartRate
    }
}

public struct Detection: Codable, Equatable {
    public let rule: String
    public let layer: MeasurementLayer
    public let observed: Double
    public let threshold: Double
    public let units: String
    public let baseline: Double?
    public let baselineObservations: Int
    public let minimumBytes: UInt64?
    public let consecutiveIntervals: Int?
    public var periodStart: Date? = nil
    public var periodEnd: Date? = nil
}

public struct Detector {
    private struct State {
        var previousEnd: Date?
        var sustained = 0
        var recentHigh: [Bool] = []
        var active: Set<String> = []
        var writeSizes: [Double] = []
        var commandRates: [Double] = []
        var utcDay: Int?
        var dayBytes: Double = 0
        var daySeconds: Double = 0
        var dailyVolumes: [Double] = []

        mutating func crossing(_ rule: String, active condition: Bool) -> Bool {
            if condition { return active.insert(rule).inserted }
            active.remove(rule)
            return false
        }
    }

    private struct Key: Hashable {
        let layer: MeasurementLayer
        let device: String
    }

    private let policy: DetectionPolicy
    private var states: [Key: State] = [:]
    private var elevatedProcesses: [String: Int] = [:]

    public init(policy: DetectionPolicy) { self.policy = policy }

    public mutating func block(_ interval: BlockInterval, cadence: Int) -> [Detection] {
        let key = Key(layer: .block, device: interval.device)
        guard interval.qualifies(cadence: cadence), let bytes = interval.bytesWritten else {
            states.removeValue(forKey: key)
            return []
        }
        var state = states[key] ?? State()
        if state.previousEnd != interval.start { state = State() }
        defer {
            state.previousEnd = interval.end
            states[key] = state
        }
        let rate = Double(bytes) / interval.elapsedSeconds
        let burst = rate >= policy.blockRate && bytes >= policy.blockMinimumBytes
        state.sustained = rate >= policy.sustainedRate ? min(state.sustained + 1, policy.sustainedCount) : 0
        state.recentHigh.append(burst)
        if state.recentHigh.count > 5 { state.recentHigh.removeFirst() }
        let high = state.recentHigh.filter { $0 }.count
        var results: [Detection] = []
        if state.crossing("block-burst", active: burst) {
            results.append(event("block-burst", .block, rate, policy.blockRate, "bytes/second",
                                 minimumBytes: policy.blockMinimumBytes))
        }
        if state.crossing("block-sustained", active: state.sustained >= policy.sustainedCount) {
            results.append(event("block-sustained", .block, rate, policy.sustainedRate, "bytes/second",
                                 intervals: policy.sustainedCount))
        }
        if state.crossing("block-repeated", active: high >= 3 && burst) {
            results.append(event("block-repeated", .block, Double(high), 3, "high intervals in last five",
                                 minimumBytes: policy.blockMinimumBytes))
        }
        return results
    }

    public mutating func smart(_ interval: Interval, device: String) -> [Detection] {
        let key = Key(layer: .smart, device: device)
        var state = states[key] ?? State()
        defer { states[key] = state }
        guard interval.flags.isEmpty, let seconds = interval.wallSeconds,
              let rate = interval.writeBytesPerSecond else {
            state.active.removeAll()
            state.utcDay = nil
            state.daySeconds = 0
            state.dayBytes = 0
            return []
        }
        var results: [Detection] = []
        if state.crossing("smart-write-rate", active: rate >= policy.smartRate) {
            results.append(event("smart-write-rate", .smart, rate, policy.smartRate, "bytes/second"))
        }
        let sizeShift = interval.averageWriteCommandBytes.flatMap {
            shift("smart-command-size", value: $0, units: "bytes/command", history: &state.writeSizes)
        }
        if state.crossing("smart-command-size", active: sizeShift != nil), let sizeShift { results.append(sizeShift) }
        let commandShift = interval.writeCommands.flatMap(Double.init).flatMap {
            shift("smart-command-frequency", value: $0 / seconds, units: "commands/second", history: &state.commandRates)
        }
        if state.crossing("smart-command-frequency", active: commandShift != nil), let commandShift { results.append(commandShift) }
        let day = Int(floor(interval.start.timeIntervalSince1970 / 86400))
        let endDay = Int(floor(interval.end.timeIntervalSince1970 / 86400))
        if state.utcDay != day {
            if let previous = state.utcDay, previous == day - 1, state.daySeconds >= 0.95 * 86400,
               var change = shift("smart-daily-volume", value: state.dayBytes, units: "bytes/observed UTC day",
                                  history: &state.dailyVolumes, minimumHistory: 7, lookback: 30) {
                change.periodStart = Date(timeIntervalSince1970: Double(previous) * 86400)
                change.periodEnd = Date(timeIntervalSince1970: Double(day) * 86400)
                results.append(change)
            }
            state.utcDay = day
            state.dayBytes = 0
            state.daySeconds = 0
        }
        if day == endDay {
            state.dayBytes += rate * seconds
            state.daySeconds += seconds
        }
        return results
    }

    public mutating func swap(pages: UInt64?, qualified: Bool) -> Detection? {
        let key = Key(layer: .vm, device: "")
        var state = states[key] ?? State()
        defer { states[key] = state }
        let high = qualified && (pages ?? 0) >= 256
        state.sustained = high ? min(3, state.sustained + 1) : 0
        guard state.crossing("vm-repeated-swap-outs", active: state.sustained == 3), let pages else { return nil }
        return event("vm-repeated-swap-outs", .vm, Double(pages), 256, "pages/interval", intervals: 3)
    }

    public mutating func process(_ frame: NativeFrame, cadence: Int) -> [(ProcessContribution, Detection)] {
        guard let start = frame.intervalStart, let seconds = frame.elapsedSeconds,
              frame.sleepGap == false, seconds > 0, seconds <= Double(cadence) * 1.5,
              abs(frame.time.timeIntervalSince(start) - seconds) <= 2 else {
            elevatedProcesses.removeAll()
            return []
        }
        var current: [String: Int] = [:]
        var results: [(ProcessContribution, Detection)] = []
        for row in frame.processes {
            let rate = Double(row.writtenBytes) / seconds
            guard rate >= policy.sustainedRate else { continue }
            let key = "\(frame.bootIdentity ?? "-")/\(row.pid)/\(row.start)"
            let prior = elevatedProcesses[key] ?? 0
            current[key] = min(prior + 1, policy.sustainedCount)
            if prior == policy.sustainedCount - 1 {
                results.append((row, event("process-persistent-writes", .process, rate, policy.sustainedRate,
                                           "observed bytes/second", intervals: policy.sustainedCount)))
            }
        }
        elevatedProcesses = current
        return results
    }

    public mutating func retainDevices(_ devices: Set<String>) {
        states = states.filter { $0.key.device.isEmpty || devices.contains($0.key.device) }
    }

    private func shift(_ rule: String, value: Double, units: String, history: inout [Double],
                       minimumHistory: Int = 24, lookback: Int = 60) -> Detection? {
        defer {
            history.append(value)
            if history.count > lookback { history.removeFirst() }
        }
        guard history.count >= minimumHistory else { return nil }
        let sorted = history.sorted()
        let median = sorted[sorted.count / 2]
        guard median > 0, value >= median * 3 else { return nil }
        return event(rule, .smart, value, median * 3, units, baseline: median, observations: history.count)
    }

    private func event(_ rule: String, _ layer: MeasurementLayer, _ observed: Double,
                       _ threshold: Double, _ units: String, baseline: Double? = nil,
                       observations: Int = 0, minimumBytes: UInt64? = nil, intervals: Int? = nil) -> Detection {
        Detection(rule: rule, layer: layer, observed: observed, threshold: threshold, units: units,
                  baseline: baseline, baselineObservations: observations, minimumBytes: minimumBytes,
                  consecutiveIntervals: intervals)
    }
}
