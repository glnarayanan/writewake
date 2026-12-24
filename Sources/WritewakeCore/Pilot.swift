import Darwin
import Foundation

public enum PilotTrust {
    public static func validate(_ path: String, directory: Bool = false, executable: Bool = false,
                                privateLeaf: Bool = false, allowLeafSymlink: Bool = false) throws -> String {
        guard getuid() != 0, getuid() == geteuid(), path.hasPrefix("/"),
              !path.contains(where: { $0.isNewline || $0 == "\0" }),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw WritewakeError("Pilot trust checks require a regular user and an absolute path without traversal")
        }
        func check(_ name: String, leaf: Bool) throws {
            var info = stat()
            guard lstat(name, &info) == 0, info.st_uid == 0 || info.st_uid == getuid(),
                  info.st_mode & S_IFMT == (leaf && !directory ? S_IFREG : S_IFDIR) else {
                throw WritewakeError("Invalid pilot path type or owner: " + name)
            }
            let sticky = !leaf && info.st_uid == 0 && info.st_mode & S_ISVTX != 0
            guard info.st_mode & 0o022 == 0 || sticky else {
                throw WritewakeError("Pilot path is writable by group or others: " + name)
            }
            if leaf && privateLeaf {
                guard info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                    throw WritewakeError("Pilot path must be private and user-owned: " + name)
                }
            }
            if leaf && !directory {
                guard info.st_nlink == 1, info.st_mode & (S_ISUID | S_ISGID) == 0 else {
                    throw WritewakeError("Pilot file has unsafe links or set-ID permissions: " + name)
                }
            }
            try checkACL(name)
        }
        func checkACL(_ name: String) throws {
            if let acl = acl_get_link_np(name, ACL_TYPE_EXTENDED) {
                defer { acl_free(UnsafeMutableRawPointer(acl)) }
                var entry: acl_entry_t?
                var position = Int32(ACL_FIRST_ENTRY.rawValue)
                while acl_get_entry(acl, position, &entry) == 0 {
                    var tag = acl_tag_t(rawValue: 0)
                    guard let entry, acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else {
                        throw WritewakeError("Pilot path has a granting or unrecognized ACL: " + name)
                    }
                    position = Int32(ACL_NEXT_ENTRY.rawValue)
                }
            } else if errno != ENOENT && errno != ENOTSUP {
                throw WritewakeError("Cannot inspect pilot ACL: " + name)
            }
        }
        func resolve(_ parts: [String], base: [String], hops: Int) throws -> [String] {
            guard hops <= 32 else { throw WritewakeError("Too many links in pilot path") }
            var resolved = base
            for (index, part) in parts.enumerated() {
                if part == "." { continue }
                if part == ".." { if !resolved.isEmpty { resolved.removeLast() }; continue }
                let current = "/" + (resolved + [part]).joined(separator: "/")
                let last = index == parts.count - 1
                var info = stat()
                guard lstat(current, &info) == 0 else { throw WritewakeError("Missing pilot path: " + current) }
                if info.st_mode & S_IFMT == S_IFLNK {
                    guard (!last || allowLeafSymlink || hops > 0), info.st_uid == 0 || info.st_uid == getuid() else {
                        throw WritewakeError("Unapproved pilot symlink: " + current)
                    }
                    try checkACL(current)
                    let target = try FileManager.default.destinationOfSymbolicLink(atPath: current)
                    let remainder = Array(parts.dropFirst(index + 1))
                    return try resolve(target.split(separator: "/").map(String.init) + remainder,
                                       base: target.hasPrefix("/") ? [] : resolved, hops: hops + 1)
                }
                try check(current, leaf: last)
                resolved.append(part)
            }
            return resolved
        }
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { throw WritewakeError("Pilot path cannot be the root directory") }
        try check("/", leaf: false)
        let resolved = "/" + (try resolve(parts, base: [], hops: 0)).joined(separator: "/")
        // A symlink in an ancestor does not authorize a symlink at the original leaf.
        if !allowLeafSymlink {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else {
                throw WritewakeError("Unapproved pilot leaf symlink: " + path)
            }
        }
        try check(resolved, leaf: true)
        if executable && access(resolved, X_OK) != 0 { throw WritewakeError("Pilot executable is not executable: " + path) }
        return resolved
    }
}

public struct PilotPolicy {
    // Batch writes to stay under the 5 MB/day budget. Freshness allows one missed flush.
    public static let persistSeconds = 900
    // The shortest gap between a batch and an early save triggered by an incident.
    public static let urgentSeconds = 120
    public var nativeFreshness: Double = 1800
    public var smartFreshness: Double = 1800
    public var restartWindow: Double = 900
    public var restartLimit = 3
    public var storageWarning: UInt64 = 80_000_000
    public var storageStop: UInt64 = 100_000_000
    public init() {}
}

public struct PilotClock: Codable, Equatable {
    public let boot: String?
    public let awake: Double
    public let wall: Date
    public let continuous: Double?

    public init(boot: String?, awake: Double, wall: Date, continuous: Double? = nil) {
        self.boot = boot
        self.awake = awake
        self.wall = wall
        self.continuous = continuous
    }

    public static func now(boot: String?) -> Self {
        Self(boot: boot, awake: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9, wall: Date(),
             continuous: Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9)
    }

    public func spansSleep(since earlier: Self) -> Bool {
        guard let age = awakeAge(of: earlier), let continuous, let old = earlier.continuous else { return false }
        return continuous - old - age > 2
    }

    public func awakeAge(of earlier: Self) -> Double? {
        guard let boot, boot == earlier.boot, awake >= earlier.awake else { return nil }
        return awake - earlier.awake
    }
}

public struct PilotHealth: Codable {
    public var running = false
    public var pausedReason: String?
    public var lastNative: PilotClock?
    public var lastSMART: PilotClock?
    public var lastHeartbeat: PilotClock?
    public var lastStarted: PilotClock?
    public var lastWakeObservation: PilotClock?
    public var nativeFailures = 0
    public var smartFailures = 0
    public var persistenceFailures = 0
    // Preserve the latest failure after a successful retry clears the streak.
    public var lastNativeFailure: Date?
    public var lastSMARTFailure: Date?
    public var lastPersistenceFailure: Date?
    public var nativeIssue: String?
    public var smartIssue: String?
    public var configurationIssue: String?
    public var persistenceIssue: String?
    public var unexpectedStops: [PilotClock] = []
    public var storageBytes: UInt64 = 0
    public init() {}

    public mutating func start(_ now: PilotClock, policy: PilotPolicy) {
        unexpectedStops = unexpectedStops.filter {
            if let boot = now.boot, let previousBoot = $0.boot, boot != previousBoot { return false }
            let elapsed: Double
            if now.boot != nil, now.boot == $0.boot, let current = now.continuous, let earlier = $0.continuous {
                elapsed = current - earlier
            } else { elapsed = now.wall.timeIntervalSince($0.wall) }
            return elapsed >= 0 && elapsed < policy.restartWindow
        }
        if running {
            // A changed boot is not a crash of the current launchd job.
            if lastHeartbeat?.boot == nil || now.boot == nil || lastHeartbeat?.boot == now.boot {
                unexpectedStops.append(now)
            }
        }
        if unexpectedStops.count >= policy.restartLimit { pausedReason = "Repeated unexpected termination" }
        lastStarted = now
        running = pausedReason == nil
    }

    public mutating func persisted(native: Bool, smart: Bool, now: PilotClock) {
        if native { lastNative = now }
        if smart { lastSMART = now }
    }

    public mutating func persistenceFailed(_ issue: String, at time: Date = Date()) {
        lastPersistenceFailure = time
        persistenceFailures += 1
        persistenceIssue = String(issue.prefix(512))
        if persistenceFailures >= 3 { pausedReason = "Repeated storage persistence failure" }
    }

    public mutating func storage(_ bytes: UInt64, policy: PilotPolicy) {
        storageBytes = bytes
        if bytes >= policy.storageStop { pausedReason = "Pilot storage stop threshold reached" }
    }

    public mutating func observeWake(at timestamp: PilotClock) -> Bool {
        guard let previous = lastHeartbeat, timestamp.spansSleep(since: previous) else { return false }
        // A tick and its subsequent save may both observe the same heartbeat gap.
        if let wake = lastWakeObservation, wake.awakeAge(of: previous) != nil,
           !timestamp.spansSleep(since: wake) { return false }
        lastWakeObservation = timestamp
        return true
    }

    public func freshness(_ value: PilotClock?, now: PilotClock, limit: Double) -> String {
        if let lastHeartbeat, now.spansSleep(since: lastHeartbeat) { return "awaiting-after-wake" }
        if let wake = lastWakeObservation, let grace = now.awakeAge(of: wake), grace < limit {
            // Require wake <= committed sample <= inspection on the same boot.
            guard let value, value.awakeAge(of: wake) != nil, now.awakeAge(of: value) != nil else {
                return "awaiting-after-wake"
            }
        }
        if let value, let age = now.awakeAge(of: value) { return age >= limit ? "stale" : "fresh" }
        if let lastStarted, let age = now.awakeAge(of: lastStarted) { return age >= limit ? "stale" : "awaiting-first-sample" }
        return "unknown-clock"
    }

    public static func bytes(in directory: URL) throws -> UInt64 {
        // The resident collector scans twice per tick. Drain Foundation's temporary
        // directory entries here even when the caller has no event-loop pool.
        try autoreleasepool { try inventoryBytes(in: directory) }
    }

    static func inventoryBytes(in directory: URL) throws -> UInt64 {
        var scanError: Error?
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [],
                    errorHandler: { _, error in scanError = error; return false }) else {
            throw WritewakeError("Could not enumerate pilot storage")
        }
        var total: UInt64 = 0
        var count = 0
        // Count each directory entry conservatively and never traverse symbolic links.
        for case let url as URL in files {
            var info = stat()
            count += 1
            guard count <= 4096, lstat(url.path, &info) == 0 else {
                throw WritewakeError("Pilot storage inventory exceeded its bound or could not be read")
            }
            if info.st_mode & S_IFMT == S_IFLNK { files.skipDescendants() }
            let bytes = max(UInt64(max(0, info.st_size)), UInt64(max(0, info.st_blocks)) * 512)
            total += bytes
        }
        if let scanError { throw scanError }
        return total
    }
}
