import CProcess
import Darwin
import Foundation

/// Whether the background watcher is alive and saving. Derived from its lock and its newest
/// saved sample, so checking costs the watcher nothing and never touches its files.
public struct MonitorStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case running, starting, delayed, stopped, never
    }

    public let state: State
    public let lastSaved: Date?
    /// Time the Mac has been awake since the last save. Sleep does not make monitoring late.
    public let awakeSecondsSinceSave: Double?
    public let problem: String?

    public var isHealthy: Bool { (state == .running || state == .starting) && problem == nil }

    public var headline: String {
        switch state {
        case .running: problem == nil ? "Monitoring is on" : "Monitoring is on, with a problem"
        case .starting: "Monitoring just started"
        case .delayed: "Monitoring is running but not saving"
        case .stopped: "Monitoring is off"
        case .never: "Monitoring has not started yet"
        }
    }

    /// Samples are saved every 15 minutes. Allow one missed save.
    static let limit = Double(PilotPolicy.persistSeconds) * 2 + 60

    public static func evaluate(latest: StorageSample?, lastWindowEnd: Date?, watching: Bool,
                                now: PilotClock = .now(boot: NativeCollectors.bootIdentity())) -> Self {
        let saved = [latest?.time, lastWindowEnd].compactMap { $0 }.max()
        guard let saved else {
            return Self(state: watching ? .starting : .never, lastSaved: nil, awakeSecondsSinceSave: nil, problem: nil)
        }
        var age: Double?
        if let latest, let awake = latest.awake, let boot = latest.boot, boot == now.boot {
            // A later window without a sample still proves the watcher saved.
            let lead = max(0, saved.timeIntervalSince(latest.time))
            age = max(0, now.awake - Double(awake) / 1e9 - lead)
        } else if latest == nil || latest?.boot == nil { age = max(0, now.wall.timeIntervalSince(saved)) }
        let state: State = !watching ? .stopped
            : age.map { $0 <= limit } == true ? .running
            // Before the first save after a restart, only this session's awake time counts.
            : age == nil ? (now.awake <= limit ? .starting : .delayed) : .delayed
        let problem = watching && latest?.hasWriteUnits == false ? latest?.issue ?? "SSD counters are unavailable" : nil
        return Self(state: state, lastSaved: saved, awakeSecondsSinceSave: age, problem: problem)
    }

    /// Asks who holds the watcher's lock without taking it, so a check can never block a restart.
    public static func isWatching(_ directory: URL) -> Bool {
        let fd = open(directory.appendingPathComponent("watch.lock").path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var lock = flock()
        lock.l_type = Int16(F_RDLCK)
        lock.l_whence = Int16(SEEK_SET)
        return fcntl(fd, F_GETLK, &lock) == 0 && lock.l_type != Int16(F_UNLCK)
    }
}
