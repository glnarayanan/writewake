import Foundation
import Testing
@testable import WritewakeCore

private func withDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                           attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

@Test func overviewRejectsMissingStateWithoutCreatingAnything() throws {
    try withDirectory { root in
        #expect(throws: WritewakeError.self) { try History(reading: root) }
        #expect(throws: WritewakeError.self) { try History(reading: root.appendingPathComponent("other")) }
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(files.isEmpty)
    }
}

@Test func overviewUsesReadOnlySnapshotAndExistingReports() throws {
    try withDirectory { root in
        let history = try History(directory: root)
        let now = Date(timeIntervalSince1970: 100000)
        func sample(_ index: Int, device: String = "disk", source: String = "live") -> StorageSample {
            let timestamp = UInt64(index + 1000) * 1_000_000_000
            return StorageSample(machine: history.machine, device: device, time: now.addingTimeInterval(Double(index)),
                                 source: source, boot: "fixture", continuous: timestamp, awake: timestamp,
                                 smart: SMART(counters: ["data_units_written": String(index + 1000)],
                                              exitStatus: 4, warnings: []))
        }
        try history.append([sample(-900), sample(-600), sample(-300), sample(-900, device: "older"),
                            sample(-100, source: "smartctl-json")])
        let frame = NativeFrame(time: now, coverage: ProcessCoverage(), observedProcessWriteBytes: "100",
                                processes: [], block: [])
        try history.record(Anomaly(id: UUID(), machine: history.machine, reason: "fixture",
                                   trigger: nil, thresholdBytesPerSecond: 1, preceding: [], triggering: frame))
        let reader = try History(reading: root)
        let since = now.addingTimeInterval(-650)
        let samples = try reader.overviewSamples(since: since)
        let report = try #require(Reports.summarize(samples, since: since).first { $0.device == "disk" })
        #expect(samples.count == 4)
        #expect(report.observedWriteBytes == "153600000")
        #expect(report.intervals.count == 1)
        #expect(try reader.recentAnomalies(since: since).map(\.disposition) == ["fixture"])
        #expect(throws: WritewakeError.self) { try reader.append([sample(0)]) }
        #expect(try history.read().count == 5)
    }
}

@Test func failedAttemptBetweenSleepGapsPreservesOneVolumeWithoutRate() throws {
    func sample(_ seconds: UInt64, awake: UInt64, units: String?) -> StorageSample {
        StorageSample(machine: "fixture", device: "drive", time: Date(timeIntervalSince1970: Double(seconds)),
                      source: "live", boot: "boot", continuous: seconds * 1_000_000_000, awake: awake * 1_000_000_000,
                      smart: units.map { SMART(counters: ["data_units_written": $0], exitStatus: 4, warnings: []) },
                      issue: units == nil ? "SMART command timed out" : nil)
    }
    let rows = [sample(0, awake: 0, units: "100"), sample(1800, awake: 25, units: nil),
                sample(2700, awake: 35, units: "900")]
    let report = try #require(Reports.summarize(rows).first)
    #expect(report.observedWriteBytes == "409600000")
    #expect(report.intervals.count == 1)
    #expect(report.qualifiedPeakBytesPerSecond == nil)
    let interval = try #require(report.intervals.first)
    #expect(interval.flags.contains("sleep gap"))
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1))
    #expect(detector.smart(interval, device: "drive").isEmpty)
}

@Test func discoveryDoesNotCreateStateOrIgnoreRecoveryFiles() throws {
    try withDirectory { root in
        let absent = root.appendingPathComponent("absent")
        #expect(try History.existing(in: absent) == nil)
        #expect(try History.existing(in: root) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        for suffix in ["-journal", "-wal", "-shm"] {
            let file = root.appendingPathComponent("history.sqlite3" + suffix)
            try Data("fixture".utf8).write(to: file)
            #expect(throws: WritewakeError.self) { try History.existing(in: root) }
            #expect(try Data(contentsOf: file) == Data("fixture".utf8))
            try FileManager.default.removeItem(at: file)
        }
    }
}

@Test func discoveryRejectsUnsafeOrBrokenState() throws {
    try withDirectory { root in
        let directory = root.appendingPathComponent("state")
        let link = root.appendingPathComponent("link")
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        #expect(throws: WritewakeError.self) { try History.existing(in: directory) }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try fm.createSymbolicLink(at: link, withDestinationURL: directory)
        #expect(throws: WritewakeError.self) { try History.existing(in: link) }
        let db = directory.appendingPathComponent("history.sqlite3")
        try fm.createSymbolicLink(at: db, withDestinationURL: root.appendingPathComponent("missing"))
        #expect(throws: WritewakeError.self) { try History.existing(in: directory) }
        try fm.removeItem(at: db)
        try Data().write(to: db)
        #expect(throws: WritewakeError.self) { try History.existing(in: directory) }
        #expect(try Data(contentsOf: db).isEmpty)
    }
}

@Test func discoveryReusesCommittedIdentityWithoutWriting() throws {
    try withDirectory { root in
        let source = try History(directory: root)
        let opened = try History.existing(in: root)
        let reader = try #require(opened)
        #expect(reader.salt == source.salt && reader.machine == source.machine)
        #expect(try reader.integrity())
        #expect(throws: WritewakeError.self) { try reader.setDiagnosticsPaused(true) }
        let device = Device(id: "test", bsdName: "disk8", model: "Synthetic", capacity: nil,
                            firmware: nil, transport: nil, internalDrive: true, solidState: true,
                            smartCapable: true, registryGeneration: nil, block: nil, relatedMedia: [])
        let anonymous = device.withoutHistoryID()
        #expect(device.monitored && device.id == "test")
        #expect(anonymous.id == nil && anonymous.bsdName == device.bsdName)
    }
}

@Test func orphanedRecoveryFilesBlockCreationAndBackup() throws {
    try withDirectory { root in
        let source = try History(directory: root.appendingPathComponent("source"))
        let db = root.appendingPathComponent("history.sqlite3")
        for suffix in ["-journal", "-wal", "-shm"] {
            let recovery = URL(fileURLWithPath: db.path + suffix)
            let bytes = Data("fixture".utf8)
            try bytes.write(to: recovery)
            #expect(throws: WritewakeError.self) { try History(directory: root) }
            #expect(throws: WritewakeError.self) { try source.backup(to: db) }
            #expect(!FileManager.default.fileExists(atPath: db.path))
            #expect(try Data(contentsOf: recovery) == bytes)
            try FileManager.default.removeItem(at: recovery)
        }
        try source.backup(to: db)
        #expect(try History(reading: root).machine == source.machine)
    }
}
