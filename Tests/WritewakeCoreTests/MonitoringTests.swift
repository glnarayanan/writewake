import Foundation
import Testing
@testable import WritewakeCore

private func date(_ value: Double) -> Date { Date(timeIntervalSince1970: value) }

private func block(_ start: Double, _ bytes: UInt64?, device: String = "synthetic",
                   elapsed: Double = 30, sleep: Bool = false) -> BlockInterval {
    BlockInterval(device: device, start: date(start), end: date(start + 30), elapsedSeconds: elapsed,
                  bytesRead: 0, bytesWritten: bytes, readOperations: 0, writeOperations: 1, sleepGap: sleep)
}

private func frame(at time: Double, boot: String? = "synthetic-boot",
                   processes: [ProcessContribution] = []) -> NativeFrame {
    NativeFrame(time: date(time), intervalStart: date(time - 30), coverage: ProcessCoverage(),
                observedProcessWriteBytes: "5", processes: processes, block: [],
                bootIdentity: boot, elapsedSeconds: 30, sleepGap: false)
}

@Test func lifecycleSeparatesReuseDenialAndDisappearance() {
    let result = NativeSampler.Lifecycle(previous: [1: 10, 2: 40, 3: 77, 4: 81],
        listedBefore: [1, 2, 3, 4, 5], current: [1: 12, 4: 81, 5: 91, 6: 101],
        listedNow: [1, 3, 4, 5, 6], complete: true)
    #expect(result.reused == 1)
    #expect(result.noLongerListed == 1)
    #expect(result.unavailable == 1)
    #expect(result.newlyReadable == 1)
    #expect(result.firstSeen == 1)
    let partial = NativeSampler.Lifecycle(previous: [1: 10], listedBefore: [1], current: [:], listedNow: [],
                                          complete: false)
    #expect(partial.noLongerListed == nil)
}

@Test func genericBundleGroupingUsesOuterBundle() {
    let bundle = NativeSampler.applicationBundle(in: "/Applications/Sample App.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper")
    #expect(bundle?.name == "Sample App")
    #expect(bundle?.url.lastPathComponent == "Sample App.app")
    #expect(NativeSampler.applicationBundle(in: "/tmp/something.app/tool") == nil)
    #expect(NativeSampler.applicationBundle(in: "/usr/libexec/example") == nil)
}

@Test func blockBurstRequiresRateAndBytesAndDeduplicates() throws {
    let policy = try DetectionPolicy(blockRate: 5, blockMinimumBytes: 180, sustainedRate: 4, sustainedCount: 3)
    var detector = Detector(policy: policy)
    #expect(detector.block(block(0, 179), cadence: 30).isEmpty)
    #expect(detector.block(block(30, 180), cadence: 30).map(\.rule) == ["block-burst"])
    #expect(detector.block(block(60, 240), cadence: 30).map(\.rule) == ["block-sustained"])
    #expect(detector.block(block(90, 240), cadence: 30).map(\.rule) == ["block-repeated"])
    #expect(detector.block(block(120, 240), cadence: 30).isEmpty)
    #expect(detector.block(block(150, 1), cadence: 30).isEmpty)
    #expect(detector.block(block(180, 180), cadence: 30).contains { $0.rule == "block-burst" })
}

@Test func sleepMissingCountersAndDriverGapsDoNotExtendSustainedActivity() throws {
    let policy = try DetectionPolicy(blockRate: 10, blockMinimumBytes: 400, sustainedRate: 4, sustainedCount: 2)
    var detector = Detector(policy: policy)
    #expect(detector.block(block(0, 120), cadence: 30).isEmpty)
    #expect(detector.block(block(30, 999, sleep: true), cadence: 30).isEmpty)
    #expect(detector.block(block(60, 120), cadence: 30).isEmpty)
    #expect(detector.block(block(90, nil), cadence: 30).isEmpty)
    #expect(detector.block(block(120, 120), cadence: 30).isEmpty)
    #expect(detector.block(block(180, 120), cadence: 30).isEmpty)
    #expect(detector.block(block(210, 120, device: "other"), cadence: 30).isEmpty)
    #expect(detector.block(block(210, 120), cadence: 30).map(\.rule) == ["block-sustained"])
}

@Test func missingVMAndChangesInProcessStartBreakConsecutiveEvidence() throws {
    var detector = Detector(policy: try DetectionPolicy(sustainedRate: 1, sustainedCount: 2))
    #expect(detector.swap(pages: 256, qualified: true) == nil)
    #expect(detector.swap(pages: nil, qualified: true) == nil)
    #expect(detector.swap(pages: 256, qualified: true) == nil)
    #expect(detector.swap(pages: 256, qualified: true) == nil)
    #expect(detector.swap(pages: 256, qualified: true)?.rule == "vm-repeated-swap-outs")
    #expect(detector.swap(pages: 256, qualified: true) == nil)
    func writer(_ start: UInt64) -> ProcessContribution {
        ProcessContribution(pid: 7, start: start, name: nil, application: nil, readBytes: 0,
                            writtenBytes: 60, residentBytes: 0, footprintBytes: 0)
    }
    #expect(detector.process(frame(at: 100, processes: [writer(1)]), cadence: 30).isEmpty)
    #expect(detector.process(frame(at: 130, processes: [writer(2)]), cadence: 30).isEmpty)
    #expect(detector.process(frame(at: 160, processes: [writer(2)]), cadence: 30).count == 1)
    #expect(detector.process(frame(at: 190, boot: "new", processes: [writer(2)]), cadence: 30).isEmpty)
}

@Test func commandBaselineRequiresQualifiedHistory() throws {
    let policy = try DetectionPolicy(smartRate: 1e30)
    var detector = Detector(policy: policy)
    func sample(_ n: Int, units: UInt128) -> StorageSample {
        let counters = SMART(counters: ["data_units_written": String(units), "host_writes": String(n * 10)],
                             exitStatus: 0, warnings: [])
        return StorageSample(machine: "m", device: "d", time: date(Double(n) * 300), source: "live",
                             boot: "boot", continuous: UInt64(n) * 300_000_000_000,
                             awake: UInt64(n) * 300_000_000_000, smart: counters)
    }
    for n in 0..<24 {
        let interval = try #require(Interval(sample(n, units: UInt128(n)), sample(n + 1, units: UInt128(n + 1))))
        #expect(detector.smart(interval, device: "d").isEmpty)
    }
    let changed = try #require(Interval(sample(24, units: 24), sample(25, units: 35)))
    let rule = try #require(detector.smart(changed, device: "d").first)
    #expect(rule.rule == "smart-command-size")
    #expect(rule.baselineObservations == 24)
    #expect(detector.smart(changed, device: "separate-device").isEmpty)
}

@Test func capturePolicyPersistsPauseCooldownAndDailyLimit() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory)
    let policy = try CapturePolicy(duration: 1, cooldown: 10, dailyLimit: 1, suppressOnBattery: true)
    let when = date(100_000)
    func attempt(_ offset: Double, battery: Bool?) throws -> String? {
        try history.beginCapture(Incident(time: when.addingTimeInterval(offset), anomalyID: nil, disposition: "Pending"),
                                 automatic: true, policy: policy, battery: battery)
    }
    try history.setDiagnosticsPaused(true)
    #expect(try attempt(0, battery: false) == "Automatic diagnostics paused")
    try history.setDiagnosticsPaused(false)
    #expect(try attempt(0, battery: true) == "Automatic diagnostics suppressed on battery")
    #expect(try attempt(0, battery: false) == nil)
    #expect(try attempt(1, battery: false) == "Automatic diagnostic cooldown")
    let reopened = try History(directory: directory)
    let later = Incident(time: when.addingTimeInterval(10), anomalyID: nil, disposition: "Pending")
    #expect(try reopened.beginCapture(later, automatic: true, policy: policy, battery: nil) == "Automatic diagnostic daily limit")
    #expect(try history.incidentReferences().count == 5)
    #expect(try history.incidents(id: later.id).first?.disposition == "Automatic diagnostic daily limit")
    try history.pruneDiagnostics(now: when.addingTimeInterval(50 * 86400))
    #expect(try history.incidents().isEmpty)
}

@Test func diagnosticArgumentAndExecutableConstraints() throws {
    #expect(try TraceCapture.arguments(duration: 60) ==
            ["-n", "--", "/usr/bin/fs_usage", "-w", "-f", "diskio", "-t", "60"])
    #expect(throws: WritewakeError.self) { try TraceCapture.arguments(duration: 301) }
    #expect(throws: WritewakeError.self) { try CapturePolicy(cooldown: -1) }
    #expect(throws: WritewakeError.self) { try DetectionPolicy(blockRate: .infinity) }
    #expect(!TraceCapture.trusted("/tmp/untrusted-executable"))
}

@Test func diagnosticRunnerCompletesAndRedactsLiveNames() throws {
    let result = try TraceCapture.collect(executable: "/usr/bin/printf",
        arguments: ["%s\n", "12:00:00.000 WrData B=0x10 /dev/disk42 /Example/file.db   0.123456 Fixture Worker.9"],
        devices: ["disk42"], deadlineSeconds: 2, cancellation: CaptureCancellation())
    #expect(result.status == "completed")
    #expect(result.summary.groups.first?.key.process == nil)
    #expect(result.summary.groups.first?.key.category == "database")
    #expect(result.summary.groups.first?.bytes == 16)
}

@Test func diagnosticRunnerTimesOutAndCancels() throws {
    let timeout = try TraceCapture.collect(executable: "/bin/sleep", arguments: ["30"], devices: [],
                                           deadlineSeconds: 0.12, cancellation: CaptureCancellation())
    #expect(timeout.status == "timed-out")
    let cancellation = CaptureCancellation()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { cancellation.cancel() }
    let start = ContinuousClock.now
    let cancelled = try TraceCapture.collect(executable: "/bin/sleep", arguments: ["30"], devices: [],
                                             deadlineSeconds: 2, cancellation: cancellation)
    #expect(cancelled.status == "cancelled")
    #expect(start.duration(to: .now) < .seconds(2))
}

@Test func traceHandlesChunkBoundariesAndMissingAndTruncatedFields() {
    var stream = TraceStream(devices: ["disk42"], redactProcess: false)
    let a = "12:00:12.100 WrMeta   0.123456 Unknown Worker.99\n12:00:12.200 PgOut B=0x"
    let b = "20 /dev/disk42 .../swapfile2   0.123456 W Worker.10\n"
    stream.consume(Array(a.utf8)[...])
    stream.consume(Array(b.utf8)[...])
    stream.consume(Array(repeating: 65, count: 20_000)[...])
    let summary = stream.finish()
    #expect(summary.malformed == 1)
    #expect(summary.groups.first?.key.category == "path-truncated")
    #expect(summary.groups.last?.missingBytes == 1)
    #expect(summary.groups.last?.key.process == "Unknown Worker.99")
}

@Test func apfsMultiStoreMapsLogicalSelectorsToEachWholeDisk() throws {
    let input: [String: Any] = ["Containers": [[
        "ContainerReference": "disk33",
        "PhysicalStores": [["DeviceIdentifier": "disk4s1"], ["DeviceIdentifier": "disk12s3"]],
        "Volumes": [["DeviceIdentifier": "disk33s2"], ["DeviceIdentifier": "arbitrary path"]]
    ]]]
    let data = try PropertyListSerialization.data(fromPropertyList: input, format: .xml, options: 0)
    let mapping = try APFS.mapping(data)
    #expect(mapping == ["disk4": Set(["disk33", "disk33s2"]), "disk12": Set(["disk33", "disk33s2"])])
    #expect(mapping["disk33"] == nil)
}

@Test func historicalProcessReportingDoesNotMergeIdentitiesAcrossBoots() throws {
    let first = ProcessContribution(pid: 7, start: 1, name: "Writer", application: "Fixture",
                                    readBytes: 1, writtenBytes: 2, residentBytes: 0, footprintBytes: 0,
                                    bundleIdentifier: "test.fixture")
    let same = try #require(NativeWindow([frame(at: 100, processes: [first]), frame(at: 130, processes: [first])]))
    let another = try #require(NativeWindow([frame(at: 200, boot: "different", processes: [first])]))
    let report = ProcessReport(windows: [same, another], grouping: .process)
    #expect(report.contributors.count == 2)
    #expect(report.contributors.first?.writtenBytes == "4")
    let grouped = ProcessReport(windows: [same, another], grouping: .bundle)
    #expect(grouped.contributors.first?.writtenBytes == "6")
    #expect(grouped.contributors.first?.observedWindows == 2)
}

@Test func frameHistoryUsesMonotonicAgeAndBoundedCapacity() {
    var ring = FrameHistory(seconds: 60)
    ring.append(frame(at: 555), at: 1)
    ring.append(frame(at: 1), at: 60_000_000_002)
    #expect(ring.frames.count == 1)
    for n in 0..<300 { ring.append(frame(at: Double(n)), at: 60_000_000_003 + UInt64(n)) }
    #expect(ring.frames.count == 240)
    ring.append(frame(at: 1), at: 3)
    #expect(ring.frames.count == 1)
}

@Test func incidentFollowupAndSQLiteBackupPersist() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir)
    let origin = Anomaly(id: UUID(), machine: "test", reason: "fixture", thresholdBytesPerSecond: 10,
                         preceding: [], triggering: frame(at: 90))
    try db.record(origin)
    try db.recordFollowups([origin.id], frame: frame(at: 120))
    try db.recordFollowups([origin.id], frame: frame(at: 150))
    #expect(try db.followup(origin.id)?.time == date(120))
    let backupDir = dir.appendingPathComponent("restored")
    try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    let backup = backupDir.appendingPathComponent("history.sqlite3")
    try db.backup(to: backup)
    #expect(throws: WritewakeError.self) { try db.backup(to: backup) }
    let restored = try History(directory: backupDir)
    #expect(try restored.anomaly(origin.id)?.reason == "fixture")
    #expect(try restored.integrity())
    try restored.pruneDiagnostics(now: date(40 * 86400))
    #expect(try restored.followup(origin.id) == nil)
}

@Test func budgetRejectsOversizedBatchWithoutPartialHistory() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try History(directory: dir, storageBudgetBytes: 512_000)
    let payload = String(repeating: "x", count: 80_000)
    let samples = (1...5).map {
        StorageSample(machine: "m", device: "d", time: date(Double($0)), source: "live", smart: nil, issue: payload)
    }
    #expect(throws: WritewakeError.self) { try db.append(samples) }
    #expect(try db.read().isEmpty)
    #expect(try db.integrity())
}

@Test func timeoutReapsDirectChild() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let marker = directory.appendingPathComponent("pid")
    let trace = try TraceCapture.collect(executable: "/bin/sh",
        arguments: ["-c", "printf '%s' \"$$\" > \"$1\"; exec /bin/sleep 30", "fixture", marker.path],
        devices: [], deadlineSeconds: 1, cancellation: CaptureCancellation())
    #expect(trace.status == "timed-out")
    let pid = try #require(Int32(String(contentsOf: marker, encoding: .utf8)))
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
}

@Test func archiveFromPreviousSchemaMigratesWithoutLosingEvidence() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = try History(directory: directory)
    let saved = StorageSample(machine: original.machine, device: "d", time: date(50), source: "live", smart: nil)
    try original.append([saved])
    let old = Process()
    old.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    old.arguments = [directory.appendingPathComponent("history.sqlite3").path,
                     "DROP TABLE anomaly_followups; PRAGMA user_version=4;"]
    try old.run()
    old.waitUntilExit()
    #expect(old.terminationStatus == 0)
    let migrated = try History(directory: directory)
    #expect(try migrated.read().first?.time == saved.time)
    let anomaly = Anomaly(id: UUID(), machine: original.machine, reason: "fixture", thresholdBytesPerSecond: 10,
                          preceding: [], triggering: frame(at: 90))
    try migrated.record(anomaly)
    try migrated.recordFollowups([anomaly.id], frame: frame(at: 120))
    #expect(try migrated.followup(anomaly.id)?.time == date(120))
}

@Test func dailyRuleWaitsForSevenQualifiedDaysAndLabelsObservedPeriod() throws {
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1e30))
    func sample(_ n: Int, _ units: Int) -> StorageSample {
        let time = Double(n * 300)
        let smart = SMART(counters: ["data_units_written": String(units)], exitStatus: 0, warnings: [])
        return StorageSample(machine: "m", device: "d", time: date(time), source: "live", boot: "boot",
                             continuous: UInt64(n) * 300_000_000_000, awake: UInt64(n) * 300_000_000_000, smart: smart)
    }
    var units = 0
    var rules: [Detection] = []
    for n in 0...(8 * 288) {
        let next = units + (n / 288 == 7 ? 4 : 1)
        let value = try #require(Interval(sample(n, units), sample(n + 1, next)))
        rules.append(contentsOf: detector.smart(value, device: "d"))
        units = next
    }
    let rule = try #require(rules.first)
    #expect(rules.count == 1)
    #expect(rule.rule == "smart-daily-volume")
    #expect(rule.baselineObservations == 7)
    #expect(rule.periodStart == date(7 * 86400))
    #expect(rule.periodEnd == date(8 * 86400))
}

@Test func diagnosticRunnerReportsExitedChildWithInheritedWriter() throws {
    // The fixture's short-lived grandchild retains stdout after the traced child exits.
    let result = try TraceCapture.collect(executable: "/bin/sh",
        arguments: ["-c", """
          /bin/sleep 2 &
          printf '%s\n' '12:00:00.000 WrData[A] B=0x10 /dev/disk42   0.123456 Fixture.9'
          """],
        devices: ["disk42"], deadlineSeconds: 1.5, cancellation: CaptureCancellation())
    #expect(result.status == "drained-after-exit")
    #expect(result.exitStatus == 0)
    #expect(result.assessment.outcome == "partial")
    #expect(result.summary.bytesByOperation?["WrData"] == 16)
}

@Test func diagnosticRunnerDrainsLiveScaleTraceBeforeDeadline() throws {
    let program = #"""
        BEGIN { for (i=0; i<50000; i++) print "12:13:14.123456 WrMeta[AT1P] D=0x10 B=0x1000 /dev/disk42 /Example/file   0.001234 W Synthetic Worker.123" }
        """#
    let result = try TraceCapture.collect(executable: "/usr/bin/awk", arguments: [program],
        devices: ["disk42"], deadlineSeconds: 8, cancellation: CaptureCancellation())
    #expect(result.assessment.outcome == "usable")
    #expect(result.summary.lines == 50_000)
    #expect(result.summary.eventsByOperation?["WrMeta"] == 50_000)
    #expect(result.summary.bytesByOperation?["WrMeta"] == 50_000 * 4096)
}

@Test func cancellingTraceKeepsEvidenceReapsItsChildAndAllowsAnotherCapture() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory)
    let marker = directory.appendingPathComponent("child")
    let unrelated = Process()
    unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
    unrelated.arguments = ["30"]
    try unrelated.run()
    defer {
        if unrelated.isRunning { unrelated.terminate() }
        unrelated.waitUntilExit()
    }

    let cancellation = CaptureCancellation()
    DispatchQueue.global().async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        Thread.sleep(forTimeInterval: 0.1)
        cancellation.cancel()
    }
    let event = "12:00:00.000 WrData[A] B=0x10 /dev/disk42   0.123456 Fixture.9"
    let result = try TraceCapture.collect(executable: "/bin/sh",
        arguments: ["-c", #"printf '%s\n' "$1"; printf '%s' "$$" > "$2"; exec /bin/sleep 30"#,
                    "fixture", event, marker.path],
        devices: ["disk42"], deadlineSeconds: 5, cancellation: cancellation)
    #expect(result.assessment.outcome == "cancelled")
    #expect(result.assessment.evidence == "limited")
    #expect(result.summary.bytesByOperation?["WrData"] == 16)
    let pid = try #require(Int32(String(contentsOf: marker, encoding: .utf8)))
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
    #expect(unrelated.isRunning)

    let incident = Incident(anomalyID: nil, disposition: "fixture", trace: result)
    try history.recordIncident(incident)
    let reopened = try History(directory: directory)
    #expect(try reopened.integrity())
    #expect(try reopened.incidents(id: incident.id).first?.diagnosticOutcome == "cancelled")
    let followup = try TraceCapture.collect(executable: "/usr/bin/printf", arguments: ["%s\n", event],
        devices: ["disk42"], deadlineSeconds: 2, cancellation: CaptureCancellation())
    #expect(followup.assessment.outcome == "usable")
}

@Test func maintenanceAndFullWakeKeepSMARTBytesWithoutRates() throws {
    let clocks: [(UInt64, UInt64)] = [
        (100_000_000_000, 200_000_000_000),
        (280_000_000_000, 980_250_000_000),
        (580_000_000_000, 1_300_750_000_000)
    ]
    let samples = clocks.enumerated().map { index, tick in
        StorageSample(machine: "m", device: "d", time: date(Double(tick.1 - clocks[0].1) / 1e9),
                      source: "live", boot: "boot", continuous: tick.1, awake: tick.0,
                      smart: SMART(counters: ["data_units_written": String(index * 10)], exitStatus: 0, warnings: []),
                      expectedInterval: 300)
    }
    let report = try #require(Reports.summarize(samples).first)
    #expect(report.observedWriteBytes == "10240000")
    #expect(report.qualifiedPeakBytesPerSecond == nil)
    try #require(report.intervals.count == 2)
    var detector = Detector(policy: try DetectionPolicy(smartRate: 1))
    for (index, interval) in report.intervals.enumerated() {
        let continuous = try #require(interval.wallSeconds)
        let awake = try #require(interval.awakeSeconds)
        #expect(abs(continuous - awake - [600.25, 20.5][index]) < 1e-9)
        #expect(interval.flags.contains("sleep gap"))
        #expect(interval.flags.contains("sampling gap or unknown elapsed time") == (index == 0))
        #expect(interval.writeBytes == "5120000")
        #expect(interval.writeBytesPerSecond == nil)
        #expect(detector.smart(interval, device: "d").isEmpty)
    }
}

@Test func shortSleepBreaksNativeStreakButNextFrameCanQualify() throws {
    func observation(_ start: Double, _ duration: Double, sleep: Bool) -> NativeFrame {
        let io = BlockInterval(device: "d", start: date(start), end: date(start + duration),
                               elapsedSeconds: duration, bytesRead: nil, bytesWritten: 1000,
                               readOperations: nil, writeOperations: nil, sleepGap: sleep)
        let writer = ProcessContribution(pid: 7, start: 1, name: nil, application: nil, readBytes: 0,
                                         writtenBytes: 1000, residentBytes: 0, footprintBytes: 0)
        return NativeFrame(time: io.end, intervalStart: io.start, coverage: ProcessCoverage(),
                           observedProcessWriteBytes: "1000", processes: [writer], block: [io],
                           elapsedSeconds: duration, sleepGap: sleep)
    }
    let before = observation(0, 30, sleep: false)
    let sleeping = observation(30, 50.5, sleep: true)
    let recovered = observation(80.5, 30, sleep: false)
    let mixed = try #require(NativeWindow([sleeping, recovered], cadence: 30))
    #expect(mixed.qualifiedBlockDevices == ["d"])
    #expect(mixed.observedProcessWriteBytes == "2000")
    #expect(NativeWindow([before, sleeping], cadence: 30)?.qualifiedBlockDevices == [])
    #expect(NativeWindow([observation(0, 46, sleep: false)], cadence: 30)?.qualifiedBlockDevices == [])
    #expect(NativeWindow([observation(0, 46, sleep: false)], cadence: 60)?.qualifiedBlockDevices == ["d"])
    #expect(NativeWindow([observation(0, 40, sleep: true)], cadence: 30)?.qualifiedBlockDevices == [])
    var detector = Detector(policy: try DetectionPolicy(blockRate: 1, blockMinimumBytes: 1,
                                                      sustainedRate: 1, sustainedCount: 2))
    for frame in [before, sleeping, recovered] {
        let rules = detector.block(frame.block[0], cadence: 30)
        #expect(rules.map(\.rule) == (frame.sleepGap == true ? [] : ["block-burst"]))
        #expect(detector.process(frame, cadence: 30).isEmpty)
    }
}
