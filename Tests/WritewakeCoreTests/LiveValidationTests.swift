import Foundation
import Testing
@testable import WritewakeCore

@Test func appleDiskFlagsDoNotChangeOperationAndPrivacy() {
    var trace = TraceAggregator(devices: ["disk42", "disk42s2"], redactProcess: true)
    trace.ingest("12:13:14.123456  WrData[ANT2UP]  D=0x00001234  B=0x1000  /dev/disk42  /Example/test.db  0.001234 W Synthetic Worker.123")
    trace.ingest("12:13:14.223456  WrMeta[A]   D=0x15  B=0x200  /dev/rdisk42s2    0.003456 Synthetic Worker.42")
    trace.ingest("12:13:14.323456  PgOut[S]    D=0x16  B=0x4000 /dev/disk42 /private/var/vm/swapfile7  0.001234 W Synthetic Worker.43")
    trace.ingest("12:13:14.423456  RdData[SN]   D=0x17  B=0x100 /dev/disk42 /Example/B=0xff /dev/disk90  0.001234 W Synthetic Worker.44")
    trace.ingest("12:13:14.523456  WrData[NOTADATAFLAG] B=0x200 /dev/disk42")
    trace.ingest("12:13:14.623456  WrData[S]    D=0x18  B=0x100 /dev/NFS /Example/test  0.001234 Synthetic Worker.45")
    let summary = trace.summary
    #expect(summary.bytesByOperation == ["WrData": 4096, "WrMeta": 512, "PgOut": 16384, "RdData": 256])
    #expect(summary.eventsByOperation == ["WrData": 1, "WrMeta": 1, "PgOut": 1, "RdData": 1])
    #expect(summary.bytesByCategory?["swapfile"] == 16384)
    #expect(summary.excluded == 1)
    #expect(summary.unsupported == 1)
    #expect(!summary.groups.isEmpty)
    #expect(summary.groups.allSatisfy { $0.key.process == nil })
}

@Test func allUnsupportedZeroExitReclassifiesOldTrace() throws {
    let payload = """
    {
      "status":"completed","exitStatus":0,"started":1000,"ended":11000,
      "summary":{"lines":50000,"malformed":0,"unsupported":50000,"excluded":0,
                 "overflowEvents":0,"overflowBytes":0,"groups":[]}
    }
    """
    let run = try JSON.decoder().decode(TraceRun.self, from: Data(payload.utf8))
    #expect(run.assessment.execution == "exited-zero")
    #expect(run.assessment.collection == "eof")
    #expect(run.assessment.parsing == "unsupported-format")
    #expect(run.assessment.outcome == "unsupported-format")
    #expect(run.assessment.evidence == "none")
    #expect(run.assessment.supportedFraction == 0)
    let roundTrip = try JSON.decoder().decode(TraceRun.self, from: JSON.encoder().encode(run))
    #expect(roundTrip.assessment.outcome == "unsupported-format")

    let oldIncident = """
    {"id":"00000000-0000-4000-8000-000000000001","time":1000,"disposition":"completed",
    "hostIntervals":{},"limitations":[],"trace":\(payload)}
    """
    let decoded = try JSON.decoder().decode(Incident.self, from: Data(oldIncident.utf8))
    #expect(decoded.disposition == "unsupported-format")
    #expect(decoded.diagnosticOutcome == "unsupported-format")
}

@Test func traceOutcomesSeparateIdleMalformedPartialAndPermission() throws {
    func classify(_ lines: [String]) -> String {
        var parser = TraceAggregator(devices: ["disk42"])
        for line in lines { parser.ingest(line) }
        return TraceRun(status: "completed", exitStatus: 0, started: Date(), ended: Date(),
                        summary: parser.summary).assessment.outcome
    }
    #expect(classify([]) == "no-relevant-activity")
    #expect(classify(["unexpected format"]) == "parsing-failure")
    #expect(classify(["12:13:14.1 WrData[A] B=0x1 /dev/disk45"]) == "no-relevant-activity")
    #expect(classify(["12:13:14.1 WrData[A] B=0x1 /dev/disk42"]) == "usable")
    #expect(classify(["12:13:14.1 WrData[A] /dev/disk42"]) == "partial")
    #expect(classify(["12:13:14.1 WrData[A] B=0x1 /dev/NOTFOUND"]) == "partial")
    let denied = try TraceCapture.collect(executable: "/bin/sh",
        arguments: ["-c", "printf '%s\\n' 'sudo: a password is required' >&2; exit 1"],
        devices: [], deadlineSeconds: 2, cancellation: CaptureCancellation())
    #expect(denied.assessment.outcome == "permission-denied")
    #expect(denied.summary.lines == 0)
}

@Test func smartWarningNeedsProviderMessageEvidence() throws {
    func sample(_ message: String) throws -> SMART {
        let data = try JSONSerialization.data(withJSONObject: [
            "smartctl": ["exit_status": 4, "messages": [["string": message, "severity": "error"]]],
            "nvme_smart_health_information_log": ["data_units_written": 5]
        ])
        return try SMART.parse(data, exitStatus: 4)
    }
    #expect(try sample("Read 16 entries from Error Information Log failed: synthetic reason").warnings
        .contains { $0.contains("NVMe error information log") })
    #expect(try !sample("Unrelated SMART failure").warnings.contains { $0.contains("NVMe error information log") })
}

@Test func persistedIntervalsExcludeNestedCaptureCheckpoints() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let history = try History(directory: dir)
    func observation(_ seconds: Double, _ written: Int, _ reads: Int, _ wrCommands: Int, _ rdCommands: Int,
                     swapUsed: UInt64 = 100, out: UInt64 = 100) -> StorageSample {
        let counters = SMART(counters: ["data_units_written": String(written), "data_units_read": String(reads),
                              "host_writes": String(wrCommands), "host_reads": String(rdCommands)],
                             exitStatus: 4, warnings: [])
        let vm = SystemMetrics(pageSize: 16384, swapUsed: swapUsed, vm: ["swapouts": out],
                               os: "fixture", architecture: "fixture")
        let tick = UInt64(seconds * 1e9)
        return StorageSample(machine: history.machine, device: "fixture", time: Date(timeIntervalSince1970: seconds),
                             source: "live", boot: "fixture", continuous: tick, awake: tick, smart: counters, system: vm)
    }
    try history.append([observation(100, 1, 1, 1, 1), observation(400.0, 301, 1201, 10001, 20001)])
    let before = observation(110, 10, 10, 10, 10)
    let after = observation(120, 90, 90, 90, 90, swapUsed: 134_217_828, out: 8292)
    func snapshot(_ sample: StorageSample) throws -> CaptureSnapshot {
        let frame = NativeFrame(time: sample.time, coverage: ProcessCoverage(),
                                observedProcessWriteBytes: "1", processes: [], block: [], bootIdentity: sample.boot)
        return CaptureSnapshot(time: sample.time, frame: frame, system: try #require(sample.system),
                               smart: [sample], blockCounters: [])
    }
    let incident = try Incident(anomalyID: nil, disposition: "fixture", before: snapshot(before), after: snapshot(after))
    try history.recordIncident(incident)
    let reopened = try History(directory: dir)
    let samples = try reopened.read()
    #expect(samples.count == 2)
    let report = try #require(Reports.summarize(samples).first)
    #expect(report.intervals.count == 1)
    #expect(report.observedWriteBytes == "153600000")
    let interval = try #require(report.intervals.first)
    #expect(interval.readBytes == "614400000")
    #expect(interval.writeCommands == "10000")
    #expect(interval.readCommands == "20000")
    #expect(interval.swapOutPages == 0)
    let rate = try #require(interval.writeBytesPerSecond)
    #expect(abs(rate * 3600 / 1e9 - 1.8432) < 0.002)
    let recovered = try #require(try reopened.incidents(id: incident.id).first)
    #expect(recovered.logicalSwapOutBytes == "134217728")
    #expect(recovered.swapUsedChangeBytes == "134217728")
    #expect(recovered.hostIntervals["fixture"]?.writeBytes == "40960000")
}

@Test func diskFlagVariantsPreserveOperationTotals() {
    // Synthetic operation frequencies exercise each supported flag combination.
    let histogram = [
        ("PgIn[A]", 10), ("WrData[ST2]", 10), ("WrData[ANT3]", 10), ("WrMeta[AT1P]", 10),
        ("RdData[AT1]", 10), ("RdMeta[SP]", 10), ("RdMeta[ST1]", 10), ("WrData[ST1]", 10),
        ("PgIn[AT2]", 10), ("WrData[SP]", 10), ("WrMeta[AP]", 10), ("WrData[A]", 10),
        ("PgOut[AP]", 10), ("WrData[S]", 10), ("RdMeta[S]", 10), ("RdData[AT2]", 10),
        ("RdMeta[ST1P]", 10), ("WrData[AT3]", 10)
    ]
    var trace = TraceStream(devices: ["disk42"], redactProcess: true)
    for (token, count) in histogram {
        let row = Array("12:13:14.123456  \(token)  D=0x10 B=0x1000 /dev/disk42   0.001234 W Synthetic Worker.123\r\n".utf8)
        for _ in 0..<count { trace.consume(row[...]) }
    }
    let summary = trace.finish()
    let totals = ["PgIn": 20, "WrData": 70, "WrMeta": 20, "RdData": 20, "RdMeta": 40, "PgOut": 10]
    #expect(summary.lines == 180)
    #expect(summary.unsupported == 0)
    #expect(summary.malformed == 0)
    #expect(summary.excluded == 0)
    #expect(summary.eventsByOperation == totals)
    #expect(summary.bytesByOperation == totals.mapValues { UInt64($0) * 4096 })
    #expect(!summary.groups.isEmpty)
    #expect(summary.groups.allSatisfy { $0.key.process == nil })
    let capture = TraceRun(status: "completed", exitStatus: 0, started: Date(), ended: Date(), summary: summary)
    #expect(capture.assessment.outcome == "usable")
    #expect(capture.assessment.supportedFraction == 1)
}
