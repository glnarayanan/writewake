import Foundation
import Testing
@testable import WritewakeCore

private func smart(_ written: String, exit: Int = 4) throws -> SMART {
    try SMART.parse(Data("""
    {
      "smartctl": {"exit_status": \(exit), "messages": [{"severity":"error","string":"synthetic error"}]},
      "smart_status": {"passed":true},
      "nvme_smart_health_information_log": {"nsid":-1,"data_units_written_s":"\(written)",
         "data_units_read":40,"host_writes":300,"media_errors":0,"temperature":-1}
    }
    """.utf8), exitStatus: exit)
}

private func row(_ smart: SMART?, time: Double, ns: UInt64? = nil, boot: String? = "boot",
                 machine: String = "fixture-machine", device: String = "fixture-device",
                 source: String = "live", awake: UInt64? = nil) -> StorageSample {
    StorageSample(machine: machine, device: device, time: Date(timeIntervalSince1970: time), source: source,
                boot: boot, continuous: ns, awake: awake ?? ns, smart: smart)
}

@Test func partialSMARTAndExactIntegers() throws {
    let value = try smart("18446744073709551617")
    #expect(value.passed == true)
    #expect(value.exitStatus == 4)
    #expect(value.lifetimeWriteBytes == "9444732965739290427904000")
    #expect(value.counters["media_errors"] == "0")
    #expect(value.counters["temperature"] == "-1")
    #expect(value.counters["power_cycles"] == nil)
    #expect(value.warnings.count == 2)
    #expect(throws: WritewakeError.self) {
        try SMART.parse(Data(#"{"smartctl":{"exit_status":4}}"#.utf8), exitStatus: 0)
    }
}

@Test func unsupportedSMARTFieldsRemainUnavailable() throws {
    let value = try SMART.parse(Data(#"{"smartctl":{"exit_status":2},"ata_smart_attributes":{"table":[{"id":241,"raw":{"value":999}}]}}"#.utf8))
    #expect(value.counters.isEmpty)
    #expect(value.lifetimeWriteBytes == nil)
    #expect(value.passed == nil)
}

@Test func normalDeltaAndClockAdjustments() throws {
    let one = row(try smart("1000"), time: 100, ns: 1_000_000_000)
    let two = row(try smart("1300"), time: 400, ns: 301_000_000_000)
    let interval = try #require(Interval(one, two))
    #expect(interval.writeBytes == "153600000")
    #expect(interval.wallSeconds == 300)
    #expect(interval.writeBytesPerSecond == 512_000)

    let corrected = row(try smart("1300"), time: 90, ns: 301_000_000_000)
    let stepped = try #require(Interval(one, corrected))
    #expect(stepped.flags.contains("wall clock changed"))
    #expect(stepped.writeBytesPerSecond == nil)
    #expect(stepped.writeBytes == interval.writeBytes)
}

@Test func discontinuitiesPreserveMeaning() throws {
    let one = row(try smart("1000"), time: 100, ns: 1_000_000_000)
    let slept = row(try smart("1300"), time: 1000, ns: 901_000_000_000, awake: 5_000_000_000)
    let sleep = try #require(Interval(one, slept))
    #expect(sleep.flags.contains("sleep gap"))
    #expect(sleep.writeBytes == "153600000")
    #expect(sleep.writeBytesPerSecond == nil)
    let reset = row(try smart("2"), time: 400, ns: 20, boot: "new boot")
    let reboot = try #require(Interval(one, reset))
    #expect(reboot.flags.contains("counter decreased: data_units_written"))
    #expect(reboot.wallSeconds == nil)
    #expect(reboot.writeBytes == nil)
    #expect(Interval(one, row(try smart("1300"), time: 400, device: "replacement")) == nil)
    #expect(Interval(one, row(try smart("1300"), time: 400, source: "smartctl-json")) == nil)
}

@Test func reportsRetainFailuresAndSkipBoundaryIntervals() throws {
    let example = [
        row(try smart("1000"), time: 100, ns: 1_000_000_000),
        row(nil, time: 400, ns: 301_000_000_000),
        row(try smart("1600"), time: 700, ns: 601_000_000_000),
        row(nil, time: 1000, ns: 901_000_000_000),
        row(try smart("100000"), time: 1001, machine: "another Mac", source: "writewake-export")
    ]
    let reports = Reports.summarize(example)
    let live = try #require(reports.first(where: { $0.machine == "fixture-machine" }))
    #expect(reports.count == 2)
    #expect(live.latestLive?.smart == nil)
    #expect(live.latestSMART?.smart?.counters["data_units_written"] == "1600")
    #expect(live.observedWriteBytes == "307200000")
    #expect(live.qualifiedPeakBytesPerSecond == nil)
    #expect(Reports.summarize(example, since: Date(timeIntervalSince1970: 101)).allSatisfy { $0.intervals.isEmpty })
}

@Test func sqliteIsAtomicAndDeduplicates() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory)
    let first = row(try smart("1"), time: 1)
    #expect(try history.append([first, first]) == 1)
    let conflict = row(try smart("2"), time: 1)
    #expect(throws: WritewakeError.self) {
        try history.append([row(try smart("20"), time: 5), conflict])
    }
    #expect(try history.read().count == 1)
    let other = row(try smart("2"), time: 1, machine: "other")
    #expect(try history.append([other]) == 1)
    let reloaded = try History(directory: directory)
    #expect(reloaded.machine == history.machine)
    #expect(try reloaded.read().count == 2)
    #expect(try reloaded.integrity())
}

@Test func historyRejectsSymlink() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    let db = directory.appendingPathComponent("history.sqlite3")
    try FileManager.default.createSymbolicLink(at: db, withDestinationURL: URL(fileURLWithPath: "/dev/null"))
    #expect(throws: WritewakeError.self) { try History(directory: directory) }
}

@Test func traceAggregationPreservesOperationAndCoverage() throws {
    var aggregator = TraceAggregator(devices: ["disk42"], maximumGroups: 2)
    aggregator.ingest("12:00:00.123456 WrData D=0x0000 B=0x1000 /dev/disk42 /x/My Database-wal   0.001234 W Worker Name.421")
    aggregator.ingest("12:00:00.223456 PgOut D=0x0000 B=0x80 /dev/disk42 /private/var/vm/swapfile0   0.001234 kernel task.42")
    aggregator.ingest("12:00:00.323456 RdData D=0x0000 B=0x40 /dev/disk42   0.001234 W Worker Name.421")
    aggregator.ingest("12:00:00.423456 WrData D=0x0000 B=0x80 /dev/tty0   0.001234 Worker.123")
    aggregator.ingest("12:00:00.523456 SomeOperation   0.001234 Worker.123")
    aggregator.ingest("unparseable")
    let value = aggregator.summary
    #expect(value.groups.count == 2)
    #expect(value.groups.first?.bytes == 4096)
    #expect(value.groups.first?.key.process == "Worker Name.421")
    #expect(value.groups.first?.key.category == "database-journal")
    #expect(value.groups.last?.key.category == "swapfile")
    #expect(value.overflowBytes == 64)
    #expect(value.excluded == 1)
    #expect(value.unsupported == 1)
    #expect(value.malformed == 1)
}

@Test func blockDeltaRequiresSameDriverLifetime() throws {
    func device(generation: UInt64, written: UInt64?) -> Device {
        Device(id: "fixture", bsdName: "disk42", model: nil, capacity: nil, firmware: nil,
               transport: nil, internalDrive: true, solidState: true, smartCapable: nil,
               registryGeneration: generation,
               block: BlockCounters(bytesRead: nil, bytesWritten: written,
                                    readOperations: 10, writeOperations: nil),
               relatedMedia: [])
    }
    let start = Date(timeIntervalSince1970: 0)
    let end = Date(timeIntervalSince1970: 30)
    let initial = device(generation: 1, written: 1000)
    let interval = try #require(NativeSampler.blockInterval(previous: initial,
        current: device(generation: 1, written: 1500), start: start, end: end, elapsed: 30, active: 30))
    #expect(interval.bytesWritten == 500)
    #expect(interval.bytesRead == nil)
    #expect(interval.readOperations == 0)
    #expect(NativeSampler.blockInterval(previous: initial,
        current: device(generation: 2, written: 2000), start: start, end: end, elapsed: 30, active: 30) == nil)
    let reset = try #require(NativeSampler.blockInterval(previous: initial,
        current: device(generation: 1, written: 100), start: start, end: end, elapsed: 30, active: 10))
    #expect(reset.bytesWritten == nil)
    #expect(reset.sleepGap)
}

@Test func compactNativeWindowsPersistWithHistory() throws {
    let first = Date(timeIntervalSince1970: 100)
    let last = Date(timeIntervalSince1970: 130)
    let writer = ProcessContribution(pid: 1, start: 7, name: "Worker", application: nil,
                                     readBytes: 10, writtenBytes: 30, residentBytes: 10, footprintBytes: 10)
    let frames = [
        NativeFrame(time: first, coverage: ProcessCoverage(), observedProcessWriteBytes: "100", processes: [writer], block: []),
        NativeFrame(time: last, coverage: ProcessCoverage(), observedProcessWriteBytes: "200", processes: [writer], block: [])
    ]
    let window = try #require(NativeWindow(frames))
    #expect(window.observedProcessWriteBytes == "300")
    #expect(window.contributors.first?.observedWriteBytes == "60")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory)
    try history.append([row(try smart("100"), time: 130)], nativeWindow: window)
    let read = try #require(try history.latestNativeWindow())
    #expect(read.frames == 2)
    #expect(read.contributors.first?.name == "Worker")
}
