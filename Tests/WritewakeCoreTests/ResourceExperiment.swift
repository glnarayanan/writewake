import CProcess
import CSQLite
import Darwin
import Foundation
import Testing
@testable import WritewakeCore

// Run alone with --filter boundedResourceExperiment. No real devices or process lists.
private struct Gauge {
    let bytes: UInt64
    let footprint: UInt64
    let rss: UInt64
    let heap: Int
    let sql: Int64
    let cpu: UInt64

    init() throws {
        var raw = writewake_usage()
        guard writewake_usage_for_pid(getpid(), &raw) == 0 else { throw WritewakeError("Self usage unavailable") }
        bytes = raw.written_bytes
        footprint = raw.footprint
        rss = raw.resident
        var stats = malloc_statistics_t()
        malloc_zone_statistics(nil, &stats)
        heap = stats.size_in_use
        sql = sqlite3_memory_used()
        cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
    }
}

private func fixtureFrame(_ i: Int) -> NativeFrame {
    let time = Date(timeIntervalSince1970: Double(1700000000 + i * 30))
    var coverage = ProcessCoverage()
    coverage.listed = 520
    coverage.readable = 340
    coverage.comparable = 320
    coverage.deniedSystem = 120
    coverage.deniedOtherUser = 60
    var rows: [ProcessContribution] = []
    for j in 1...16 {
        rows.append(ProcessContribution(pid: Int32(300 + j), start: UInt64(100000000000 + j),
            name: "Example Task \(j)", application: "Fixture App \(j % 4)", readBytes: UInt64(2048 * j),
            writtenBytes: UInt64(4096 * j + i), residentBytes: 20000000, footprintBytes: 11000000,
            bundleIdentifier: "org.example.test\(j % 4)", parentPID: 200, ownership: "current-user"))
    }
    let block = BlockInterval(device: "demo", start: time.addingTimeInterval(-30), end: time,
        elapsedSeconds: 30, bytesRead: 100000, bytesWritten: 600000, readOperations: 30, writeOperations: 100, sleepGap: false)
    return NativeFrame(time: time, intervalStart: block.start, coverage: coverage,
        observedProcessWriteBytes: String(rows.reduce(UInt64(0)) { $0 + $1.writtenBytes }),
        processes: rows, block: [block], bootIdentity: "fixture", elapsedSeconds: 30, sleepGap: false,
        swapOutPages: UInt64(i % 5), awakeSeconds: 30, sources: (1...16).map { j in
            // Values vary per frame so the stored timeline does not compress unrealistically well.
            ActivitySource(name: "Example Service \(j)", kind: j % 3 == 0 ? .system : .app,
                           bundle: j % 3 == 0 ? nil : "org.example.service\(j)",
                           writtenBytes: UInt64((i * 7919 + j * 104729) % 900_000))
        }, attributedWriteBytes: 600000)
}

private func fixtureSMART(_ i: Int, at time: Date) -> StorageSample {
    let smart = SMART(counters: ["data_units_written": String(i * 120), "data_units_read": String(i * 11),
        "host_writes": String(i * 1000), "host_reads": String(i * 300), "power_on_hours": "55",
        "temperature": "31", "percentage_used": "1", "available_spare": "100", "critical_warning": "0"],
        passed: true, exitStatus: 0, warnings: [], model: "Fixture NVMe", capacity: 512000000000)
    let system = SystemMetrics(pageSize: 16384, memoryBytes: 16000000000, swapTotal: 1000000000,
        swapUsed: 650000000, swapFree: 350000000, vm: ["pageins": 30000, "swapouts": 2000],
        powerSource: "AC", batteryPercent: 90, os: "fixture", architecture: "arm64")
    return StorageSample(machine: "example", device: "demo", time: time, source: "live", boot: "fixture",
        continuous: UInt64(i) * 30000000000, awake: UInt64(i) * 30000000000,
        smart: smart, system: system, expectedInterval: 300)
}

private func runReplay(_ mode: String, pool: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir)
    let database = dir.appendingPathComponent("history.sqlite3")
    let file = dir.appendingPathComponent("pilot-health.json")
    let fm = FileManager.default
    func size(_ path: String) throws -> Int { try fm.attributesOfItem(atPath: path)[.size] as! Int }
    for name in ["watch.lock", ".pilot-state", "pilot-health.json"] {
        try Data("fixture".utf8).write(to: dir.appendingPathComponent(name))
    }
    var health = PilotHealth()
    health.start(.now(boot: "fixture"), policy: PilotPolicy())
    let combined = mode == "all" || mode == "split" || mode == "everyPrune"
    let native = combined || mode == "native" || mode == "smart"
    let events = combined || mode == "event"
    let total = ["compute","ring","codec","scans","beforeFix"].contains(mode) ? 1200 : 60
    var ring = FrameHistory(seconds: 900)
    var pending: [NativeFrame] = []
    var detector = Detector(policy: try DetectionPolicy())
    var follow: UUID?
    var tx = 0, checkpoints = 0, bytes = 0, peakCount = 0, compact = 0
    let before = try size(database.path)
    func inventory(_ url: URL) throws -> UInt64 {
        if mode == "beforeFix" { return try PilotHealth.inventoryBytes(in: url) }
        return try PilotHealth.bytes(in: url)
    }
    let scans = combined || mode == "scans" || mode == "beforeFix"
    let initialBytes = try PilotHealth.bytes(in: dir)
    var marks: [Gauge] = []
    marks.reserveCapacity(7)
    marks.append(try Gauge())
    for i in 1...total {
        func tick() throws {
            if scans { _ = try inventory(dir) }
            let frame = fixtureFrame(i)
            if mode != "compute" {
                ring.append(frame, at: UInt64(i) * 30000000000)
                peakCount = max(peakCount, ring.frames.count)
            }
            _ = detector.process(frame, cadence: 30)
            _ = detector.block(frame.block[0], cadence: 30)
            pending.append(frame)
            if let id = follow {
                try db.recordFollowups([id], frame: frame)
                tx += 1
                bytes += try JSON.encoder().encode(frame).count
                follow = nil
            }
            if i.isMultiple(of: 2) {
                guard let window = NativeWindow(pending) else { throw WritewakeError("Missing window") }
                pending.removeAll(keepingCapacity: true)
                if mode == "codec" {
                    let blob = try JSON.encoder().encode(window)
                    bytes += blob.count
                    let decoded = try JSON.decoder().decode(NativeWindow.self, from: blob)
                    guard decoded.contributors.count == 16 else { throw WritewakeError("Codec mismatch") }
                }
                let smartDue = i.isMultiple(of: 10) && mode != "native"
                if native {
                    let samples = smartDue ? [fixtureSMART(i, at: frame.time)] : []
                    if mode == "split", smartDue {
                        try db.append(samples)
                        tx += 1
                    }
                    try db.append(mode == "split" ? [] : samples, nativeWindow: window)
                    tx += 1
                    bytes += try JSON.encoder().encode(window).count
                    if let sample = samples.first { bytes += try JSON.encoder().encode(sample).count }
                }
                if combined || mode == "health" || mode == "duplicate" {
                    let now = PilotClock.now(boot: "fixture")
                    health.persisted(native: true, smart: smartDue, now: now)
                    health.lastHeartbeat = now
                    let data = try JSON.encoder().encode(health)
                    try data.write(to: file, options: .atomic)
                    bytes += data.count
                    checkpoints += 1
                    if mode == "duplicate" {
                        try data.write(to: file, options: .atomic)
                        bytes += data.count
                        checkpoints += 1
                    }
                }
            }
            if events && i == 40 {
                let event = Anomaly(id: UUID(), machine: "example", reason: "test", trigger: frame.block.first,
                    thresholdBytesPerSecond: 1, preceding: Array(ring.frames.dropLast()), triggering: frame,
                    triggeringWindow: [frame], captureDisposition: "disabled")
                try db.record(event)
                follow = event.id
                tx += 1
                bytes += try JSON.encoder().encode(event).count
            }
            if mode == "everyPrune" || (combined && i == 1) {
                try db.pruneDiagnostics(now: frame.time)
                tx += 1
            }
            if scans { health.storage(try inventory(dir), policy: PilotPolicy()) }
        }
        if pool { try autoreleasepool(invoking: tick) } else { try tick() }
        if i.isMultiple(of: total / 6) { marks.append(try Gauge()) }
    }
    let first = marks[0], end = marks[6]
    #expect(peakCount == (mode == "compute" ? 0 : 31))
    if mode == "scans" || mode == "beforeFix" { #expect(health.storageBytes == initialBytes) }
    if mode == "scans" {
        // Regression guard on retained heap after warmup, excluding allocator high-water RSS.
        #expect(end.heap - marks[1].heap < 8_000_000)
    }
    #expect(pending.isEmpty && follow == nil)
    #expect(try db.integrity())
    if native {
        let windows = try db.windows(since: .distantPast)
        #expect(windows.count == total / 2)
        for window in windows {
            let payload = try JSON.encoder().encode(window)
            let packed = try (payload as NSData).compressed(using: .lzfse)
            compact += packed.length
            #expect(try packed.decompressed(using: .lzfse) as Data == payload)
        }
    }
    if events {
        let event = try #require(db.anomalies().first)
        #expect(try db.followup(event.id) != nil)
    }
    let growth = try size(database.path) - before
    #expect(!fm.fileExists(atPath: database.path + "-journal"))
    print("REPLAY", mode, pool, total, tx, checkpoints, bytes, growth, end.bytes - first.bytes,
          Double(end.cpu - first.cpu) / 1e6, compact)
    print("MEM", mode, pool, marks.map(\.footprint), marks.map(\.rss), marks.map(\.heap), marks.map(\.sql))
}

// Disposable copy of the same v5 schema. Only this case writes non-JSON payloads.
private func probeEncoding(compress: Bool) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try History(directory: dir)
    guard let canonical = realpath(dir.path, nil) else { throw WritewakeError("Invalid fixture path") }
    defer { free(canonical) }
    let path = String(cString: canonical) + "/history.sqlite3"
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK else {
        throw WritewakeError("Cannot open synthetic database")
    }
    defer { sqlite3_close(db) }
    func sql(_ command: String) throws {
        guard sqlite3_exec(db, command, nil, nil, nil) == SQLITE_OK else { throw WritewakeError("Replay SQL failed") }
    }
    func size(_ name: String) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: name)[.size] as! Int
    }
    try sql("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;")
    let length = try size(path)
    var payload = 0, journal = 0
    let first = try Gauge()
    for i in 1...30 {
        try autoreleasepool {
            let window = NativeWindow([fixtureFrame(i*2-1),fixtureFrame(i*2)])!
            let data = try JSON.encoder().encode(window)
            let blob = compress ? try (data as NSData).compressed(using: .lzfse) as Data : data
            payload += blob.count
            try sql("BEGIN IMMEDIATE")
            var q: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO native_windows(timestamp,payload) VALUES(?,?)", -1, &q, nil) == SQLITE_OK
                else { throw WritewakeError("Cannot prepare window") }
            defer { sqlite3_finalize(q) }
            try blob.withUnsafeBytes { bytes in
                defer { sqlite3_clear_bindings(q) }
                guard sqlite3_bind_double(q, 1, window.end.timeIntervalSince1970) == SQLITE_OK,
                      sqlite3_bind_blob(q, 2, bytes.baseAddress, Int32(bytes.count), nil) == SQLITE_OK,
                      sqlite3_step(q) == SQLITE_DONE else { throw WritewakeError("Cannot write fixture") }
            }
            journal += try size(path + "-journal")
            try sql("COMMIT")
        }
    }
    let last = try Gauge()
    var pages: Int32 = 0, high: Int32 = 0
    guard sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_WRITE, &pages, &high, 0) == SQLITE_OK else {
        throw WritewakeError("Missing SQLite status")
    }
    print("PACK", compress, payload, try size(path) - length, journal, pages, last.bytes - first.bytes,
          Double(last.cpu - first.cpu) / 1e6)
}

// Mirrors watch() in a compact history: 30-second frames, SMART every five minutes, one batched
// commit and health checkpoint per PilotPolicy.persistSeconds, and hourly pruning.
private func replayWatcher(hours: Int) throws -> Double {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir, compactIfNew: true)
    #expect(db.compact)
    let file = dir.appendingPathComponent("pilot-health.json")
    var health = PilotHealth()
    health.start(.now(boot: "fixture"), policy: PilotPolicy())
    let framesPerCommit = PilotPolicy.persistSeconds / 30
    var pending: [NativeFrame] = []
    var samples: [StorageSample] = []
    let first = try Gauge()
    for i in 1...(hours * 120) {
        try autoreleasepool {
            let frame = fixtureFrame(i)
            _ = try PilotHealth.bytes(in: dir)
            pending.append(frame)
            if i % 10 == 1 { samples.append(fixtureSMART(i, at: frame.time)) }
            if i % framesPerCommit == 0 {
                try db.append(samples, nativeWindow: NativeWindow(pending))
                pending.removeAll()
                samples.removeAll()
                health.persisted(native: true, smart: true, now: .now(boot: "fixture"))
                health.lastHeartbeat = .now(boot: "fixture")
                try JSON.encoder().encode(health).write(to: file, options: .atomic)
            }
            if i % 120 == 1 { try db.pruneDiagnostics(now: frame.time) }
        }
    }
    // Count the deferred write-back of WAL pages into the main file as well.
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    guard sqlite3_open_v2(dir.appendingPathComponent("history.sqlite3").path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
          sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK else {
        throw WritewakeError("Cannot checkpoint replay history")
    }
    let last = try Gauge()
    #expect(try db.windows(since: .distantPast).count == hours * 120 / framesPerCommit)
    let written = last.bytes - first.bytes
    let perDay = Double(written) * 24 / Double(hours)
    print("WATCHER", hours, written, perDay)
    return perDay
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["WRITEWAKE_RESOURCE_TEST"] == "1"))
func boundedResourceExperiment() throws {
    guard getuid() != 0 && getuid() == geteuid() else { throw WritewakeError("Run as ordinary user") }
    // The gate: projected physical writes of a resident watcher stay under 5 MB/day.
    #expect(try replayWatcher(hours: 4) < 5_000_000)
    try probeEncoding(compress: false)
    try probeEncoding(compress: true)
    for mode in ["compute", "ring", "codec", "scans", "native", "smart", "health", "duplicate", "event", "split", "everyPrune", "all", "beforeFix"] {
        for pool in (["ring","codec","scans","all"].contains(mode) ? [false, true] : [mode != "beforeFix"]) {
            try autoreleasepool { try runReplay(mode, pool: pool) }
        }
    }
}

@Test func inventoryPoolPreservesAccountingAndThrows() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let fm = FileManager.default
    try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }
    try Data("example".utf8).write(to: dir.appendingPathComponent("checkpoint"))
    let expected = try PilotHealth.inventoryBytes(in: dir)
    #expect(expected >= 7)
    for _ in 0..<32 { #expect(try PilotHealth.bytes(in: dir) == expected) }
    #expect(throws: (any Error).self) {
        try PilotHealth.bytes(in: dir.appendingPathComponent("missing"))
    }
}

@Test func boundedRetentionPreservesSMARTAndUnexpiredWindows() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir)
    for i in 1...67 {
        let frame = fixtureFrame(i)
        let window = try #require(NativeWindow([frame]))
        try db.append(i == 1 ? [fixtureSMART(i, at: frame.time)] : [], nativeWindow: window)
    }
    let boundary = fixtureFrame(66).time
    let now = boundary.addingTimeInterval(30 * 86400)
    try db.pruneDiagnostics(now: now)
    #expect(try db.windows(since: .distantPast).count == 3)
    try db.pruneDiagnostics(now: now)
    let retained = try db.windows(since: .distantPast)
    #expect(retained.count == 2 && retained.last?.end == boundary)
    #expect(try db.read().count == 1)
    #expect(try db.integrity())
}

@Test func fullDatabaseRollsBackWholeBatchAndCanReopen() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    func row(_ i: Int) -> StorageSample { fixtureSMART(i, at: fixtureFrame(i).time) }
    let machine: String
    do {
        let db = try History(directory: dir, storageBudgetBytes: 512000)
        machine = db.machine
        try db.append([row(1)])
        var oversized = row(3)
        oversized.issue = String(repeating: "x", count: 260000)
        #expect(throws: WritewakeError.self) { try db.append([row(2), oversized]) }
        #expect(try db.read().count == 1)
        #expect(try db.integrity())
        try db.append([row(4)])
    }
    let bytes = try Data(contentsOf: dir.appendingPathComponent("history.sqlite3"))
    #expect(bytes[16] == 4 && bytes[17] == 0)
    #expect(bytes[18] == 1 && bytes[19] == 1)
    #expect(bytes.count <= 512000 * 48 / 100)
    let reopened = try History(reading: dir)
    #expect(reopened.machine == machine)
    #expect(try reopened.read().map(\.time) == [row(1).time, row(4).time])
}

@Test func existingHistoryKeepsPageSizeAndRejectsIdentityLoss() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    let url = dir.appendingPathComponent("history.sqlite3")
    try Data().write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    func sql(_ statement: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(url.path, &db) == SQLITE_OK,
              sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { throw WritewakeError("Fixture SQL failed") }
    }
    try sql("PRAGMA page_size=4096; PRAGMA user_version=0;")
    let machine = try History(directory: dir).machine
    #expect(try History(directory: dir).machine == machine)
    try sql("DELETE FROM metadata WHERE key='salt'")
    let original = try Data(contentsOf: url)
    #expect(original[16] == 16 && original[17] == 0)
    #expect(throws: WritewakeError.self) { try History(directory: dir) }
    #expect(try Data(contentsOf: url) == original)
    try sql("PRAGMA user_version=0")
    #expect(throws: WritewakeError.self) { try History(directory: dir) }
}

@Test func compactSnapshotRoundTripAndRetention() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func snapshot(_ from: History, _ name: String, _ format: History.BackupFormat) throws -> URL {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("history.sqlite3")
        try from.backup(to: file, format: format)
        #expect(!FileManager.default.fileExists(atPath: file.path + "-wal"))
        #expect(try History(reading: dir).integrity())
        return dir
    }
    let original = try History(directory: root)
    let frame = fixtureFrame(10)
    let window = try #require(NativeWindow([fixtureFrame(9), frame]))
    try original.append([fixtureSMART(10, at: frame.time)], nativeWindow: window)
    let event = Anomaly(id: UUID(), machine: "example", reason: "test", trigger: frame.block.first,
        thresholdBytesPerSecond: 1, preceding: [fixtureFrame(9)], triggering: frame,
        triggeringWindow: [frame], captureDisposition: "disabled")
    try original.record(event)
    try original.recordFollowups([event.id], frame: fixtureFrame(11))
    try original.setDiagnosticsPaused(true)
    let compact = try snapshot(original, "compact", .compact)
    let writer = try History(directory: compact)
    #expect(writer.compact)
    try writer.append([fixtureSMART(20, at: fixtureFrame(20).time)])
    let copy = try snapshot(writer, "copy", .original)
    let legacy = try snapshot(writer, "legacy", .legacy)
    for dir in [copy, legacy] {
        let restored = try History(reading: dir)
        #expect(restored.compact == (dir == copy))
        #expect(restored.machine == original.machine && restored.salt == original.salt)
        #expect(try restored.diagnosticsPaused())
        #expect(try restored.read().count == 2)
        #expect(try JSON.encoder().encode(restored.windows(since: .distantPast)) == JSON.encoder().encode(original.windows(since: .distantPast)))
        #expect(try JSON.encoder().encode(restored.anomalies()) == JSON.encoder().encode(original.anomalies()))
        #expect(try JSON.encoder().encode(restored.followup(event.id)) == JSON.encoder().encode(original.followup(event.id)))
    }
    try writer.pruneDiagnostics(now: frame.time.addingTimeInterval(40 * 86400))
    #expect(try writer.anomalies().isEmpty)
    #expect(try writer.followup(event.id) == nil)
    #expect(try writer.read().count == 2)
    #expect(try original.read().count == 1)
    #expect(try original.anomalies().count == 1)
}

@Test func smartRollupKeepsHourTotalsAndFlaggedBoundaries() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir)
    // Two hours of 5-minute polls starting on an hour boundary, with one long gap.
    var rows: [StorageSample] = []
    for step in 0..<24 where step != 15 {
        let seconds = 1_699_999_200 + step * 300
        var sample = fixtureSMART(step + 1, at: Date(timeIntervalSince1970: Double(seconds)))
        sample.continuous = UInt64(step) * 300_000_000_000
        sample.awake = sample.continuous
        rows.append(sample)
    }
    try db.append(rows)
    func hourly(_ samples: [StorageSample]) -> [Double: UInt128] {
        var totals: [Double: UInt128] = [:]
        var chain = SMARTWriteChain()
        for sample in samples {
            guard let interval = chain.observe(sample), interval.flags.isEmpty,
                  let bytes = interval.writeBytes.flatMap(UInt128.init) else { continue }
            totals[(interval.end.timeIntervalSince1970 / 3600).rounded(.down), default: 0] += bytes
        }
        return totals
    }
    let before = try db.read()
    try db.pruneDiagnostics(now: rows[0].time.addingTimeInterval(31 * 86400))
    let after = try db.read()
    #expect(after.count < before.count / 2)
    #expect(hourly(after) == hourly(before))
    // The samples on both sides of the gap survive, so the gap stays visible.
    #expect(after.contains { $0.time == rows[14].time } && after.contains { $0.time == rows[15].time })
    try db.pruneDiagnostics(now: rows[0].time.addingTimeInterval(32 * 86400))
    #expect(try db.read().count == after.count)
    #expect(try db.integrity())
}

@Test func storagePressureShortensRetention() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir, storageBudgetBytes: 512_000)
    var i = 0
    while !(try db.underPressure()) {
        i += 1
        try db.append([], nativeWindow: #require(NativeWindow([fixtureFrame(i)])))
    }
    let count = try db.windows(since: .distantPast).count
    // Two days old: kept under normal 30-day retention, removed under pressure.
    try db.pruneDiagnostics(now: fixtureFrame(i).time.addingTimeInterval(2 * 86400))
    #expect(try db.windows(since: .distantPast).count == max(0, count - 64))
    #expect(try db.integrity())
}
