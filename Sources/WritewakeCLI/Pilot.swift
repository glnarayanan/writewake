import Darwin
import Foundation
import WritewakeCore

struct PilotState {
    let directory: URL
    let healthURL: URL

    init(_ path: String, prepare: Bool = false) throws {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else {
            throw WritewakeError("Pilot state requires an explicit absolute path")
        }
        let marker = url.appendingPathComponent(".pilot-state")
        if prepare && !FileManager.default.fileExists(atPath: marker.path) {
            _ = try PilotTrust.validate(url.deletingLastPathComponent().path, directory: true)
            if !FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
            _ = try PilotTrust.validate(url.path, directory: true, privateLeaf: true)
            guard try FileManager.default.contentsOfDirectory(atPath: url.path).isEmpty else {
                throw WritewakeError("Pilot preparation requires an empty directory or previously prepared pilot state")
            }
            let fd = open(marker.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { throw WritewakeError("Cannot reserve pilot state marker") }
            defer { close(fd) }
            let contents = Data("writewake-pilot-v1\n".utf8)
            guard contents.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, $0.count) }) == contents.count else {
                throw WritewakeError("Cannot write pilot state marker")
            }
        }
        let canonical = try PilotTrust.validate(url.path, directory: true, privateLeaf: true)
        directory = URL(fileURLWithPath: canonical, isDirectory: true)
        healthURL = directory.appendingPathComponent("pilot-health.json")
        let markerPath = directory.appendingPathComponent(".pilot-state").path
        _ = try PilotTrust.validate(markerPath, privateLeaf: true)
        guard try String(contentsOfFile: markerPath, encoding: .utf8) == "writewake-pilot-v1\n" else {
            throw WritewakeError("Unrecognized pilot state marker")
        }
        for name in ["history.sqlite3", "history.sqlite3-journal", "history.sqlite3-wal", "history.sqlite3-shm",
                     "watch.lock", "capture.lock", "pilot-health.json"] {
            let path = directory.appendingPathComponent(name).path
            var info = stat()
            if lstat(path, &info) == 0 { _ = try PilotTrust.validate(path, privateLeaf: true) }
            else if errno != ENOENT { throw WritewakeError("Cannot inspect pilot file " + name) }
        }
    }

    func read() throws -> PilotHealth {
        if !FileManager.default.fileExists(atPath: healthURL.path) { return PilotHealth() }
        let file = try FileHandle(forReadingFrom: healthURL)
        defer { try? file.close() }
        let data = try file.read(upToCount: 8193) ?? Data()
        guard data.count <= 8192 else { throw WritewakeError("Pilot health record is too large") }
        return try JSON.decoder().decode(PilotHealth.self, from: data)
    }

    func write(_ health: PilotHealth) throws {
        let payload = try JSON.encoder().encode(health)
        try autoreleasepool { try payload.write(to: healthURL, options: .atomic) }
    }

    func watcherHoldsLock() throws -> Bool {
        let path = directory.appendingPathComponent("watch.lock").path
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return false }
        guard fd >= 0 else { throw WritewakeError("Cannot inspect pilot watcher lock") }
        defer { close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return false }
        guard errno == EWOULDBLOCK else { throw WritewakeError("Cannot query pilot watcher lock") }
        return true
    }
}

final class PilotSession {
    let state: PilotState
    let policy: PilotPolicy
    let boot = NativeCollectors.bootIdentity()
    var health: PilotHealth

    init(_ state: PilotState, policy: PilotPolicy = PilotPolicy()) throws {
        self.state = state
        self.policy = policy
        health = try state.read()
        health.start(now, policy: policy)
        try checkStorage()
        try save()
    }

    var now: PilotClock { .now(boot: boot) }

    func checkStorage() throws {
        health.storage(try PilotHealth.bytes(in: state.directory), policy: policy)
    }

    @discardableResult
    func observeWake() -> Bool {
        let timestamp = now
        return health.observeWake(at: timestamp)
    }

    func save() throws {
        observeWake()
        health.lastHeartbeat = now
        try state.write(health)
    }

    func finish() throws {
        health.running = false
        try save()
    }
}

func pilotCommand(_ command: String, _ args: inout Arguments) throws {
    if command == "pilot-trust" {
        let directory = args.flag("--directory")
        let executable = args.flag("--executable")
        let privateLeaf = args.flag("--private")
        let resolve = args.flag("--resolve")
        let smartctl = args.flag("--smartctl")
        guard args.values.count == 1 else { throw WritewakeError("Supply one path to pilot-trust") }
        if smartctl { print(try approvedSMART(args.values[0], resolve: resolve)); return }
        print(try PilotTrust.validate(args.values[0], directory: directory, executable: executable,
                                      privateLeaf: privateLeaf, allowLeafSymlink: resolve))
        return
    }
    guard let path = try args.option("--state") else { throw WritewakeError("Supply --state for the pilot") }
    try args.done()
    let state = try PilotState(path, prepare: command == "pilot-prepare")
    if command == "pilot-prepare" { print(state.directory.path); return }
    if command == "pilot-reset" {
        let lock = try StateLock(directory: state.directory, name: "watch.lock")
        try withExtendedLifetime(lock) {
            var health = try state.read()
            guard try PilotHealth.bytes(in: state.directory) < PilotPolicy().storageStop else {
                throw WritewakeError("Pilot storage remains above the stop threshold")
            }
            health.running = false
            health.pausedReason = nil
            health.unexpectedStops = []
            health.persistenceFailures = 0
            health.persistenceIssue = nil
            health.configurationIssue = nil
            try state.write(health)
        }
        return
    }
    try emit(pilotStatus(state))
}

struct PilotStatus: Encodable {
    let watcherHoldsLock: Bool
    let status: String
    let nativeFreshness: String
    let smartFreshness: String
    let storageWarning: Bool
    let health: PilotHealth
}

func pilotStatus(_ state: PilotState) throws -> PilotStatus {
    let policy = PilotPolicy()
    var health = try state.read()
    health.storage(try PilotHealth.bytes(in: state.directory), policy: policy)
    let now = PilotClock.now(boot: NativeCollectors.bootIdentity())
    let locked = try state.watcherHoldsLock()
    let native = health.freshness(health.lastNative, now: now, limit: policy.nativeFreshness)
    let smart = health.freshness(health.lastSMART, now: now, limit: policy.smartFreshness)
    let status: String
    if health.pausedReason != nil { status = "paused" }
    else if !locked { status = health.running ? "unexpected-stop" : "stopped" }
    else if native == "stale" || smart == "stale" || health.nativeFailures > 0 || health.smartFailures > 0
        || health.persistenceFailures > 0 || health.storageBytes >= policy.storageWarning { status = "degraded" }
    else if native == "fresh" && smart == "fresh" { status = "healthy" }
    else { status = "pending-or-unverified" }
    return PilotStatus(watcherHoldsLock: locked, status: status, nativeFreshness: native, smartFreshness: smart,
                       storageWarning: health.storageBytes >= policy.storageWarning, health: health)
}

func approvedSMART(_ path: String, resolve: Bool = false) throws -> String {
    let executable = try PilotTrust.validate(path, executable: true, allowLeafSymlink: resolve)
    guard URL(fileURLWithPath: executable).lastPathComponent == "smartctl" else {
        throw WritewakeError("Approved SMART executable must resolve to a file named smartctl")
    }
    return executable
}

func recordPilotStartupFailure(_ error: Error, state: PilotState, storage: Bool = false) {
    guard let lock = try? StateLock(directory: state.directory, name: "watch.lock") else { return }
    withExtendedLifetime(lock) {
        guard var health = try? state.read() else { return }
        if storage {
            health.persistenceFailed(error.localizedDescription)
            health.pausedReason = "Pilot history could not be opened"
        } else {
            health.configurationIssue = String(error.localizedDescription.prefix(512))
            health.pausedReason = "Pilot startup configuration rejected"
        }
        health.running = false
        try? state.write(health)
    }
}
