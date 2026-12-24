import Foundation
import Testing
@testable import WritewakeCore

/// Writes two weeks of made-up activity, for trying the interfaces and taking public screenshots:
/// WRITEWAKE_DEMO=NEW_FOLDER swift test --filter demoHistory
@Test(.enabled(if: ProcessInfo.processInfo.environment["WRITEWAKE_DEMO"] != nil))
func demoHistory() throws {
    let folder = try #require(ProcessInfo.processInfo.environment["WRITEWAKE_DEMO"])
    try #require(!FileManager.default.fileExists(atPath: folder), "Choose a folder that does not exist")
    let history = try History(directory: URL(fileURLWithPath: folder), compactIfNew: true)
    let now = Date(), clock = PilotClock.now(boot: NativeCollectors.bootIdentity()), today = Calendar.current.startOfDay(for: now)
    var units = 41_000_000, swapouts: UInt64 = 0

    func sample(_ time: Date) -> StorageSample {
        // Ticks run back from now, so the newest sample looks fresh. Older ones stand in for one long session.
        let ticks = UInt64(max(1, clock.awake + 2_000_000 - now.timeIntervalSince(time)) * 1e9)
        let current = now.timeIntervalSince(time) < 1200
        let awake = current ? UInt64(max(1, clock.awake - now.timeIntervalSince(time)) * 1e9) : ticks
        return StorageSample(machine: history.machine, device: "demo-ssd", time: time, source: "live", boot: current ? clock.boot : "demo",
                             continuous: current ? awake : ticks, awake: awake,
                             smart: SMART(counters: ["data_units_written": String(units), "percentage_used": "2", "temperature": "36"],
                                          passed: true, exitStatus: 0, warnings: [], model: "Demo SSD 1 TB"),
                             system: SystemMetrics(pageSize: 16_384, vm: ["swapouts": swapouts], os: "demo", architecture: "arm64"),
                             expectedInterval: 300)
    }
    typealias Writer = (name: String, kind: SourceKind, bundle: String?, bytes: Double)
    func safari(_ bytes: Double) -> Writer { ("Safari", .app, "com.apple.Safari", bytes) }
    func photos(_ bytes: Double) -> Writer { ("Photos", .app, "com.apple.Photos", bytes) }
    func mail(_ bytes: Double) -> Writer { ("Mail", .app, "com.apple.mail", bytes) }
    let sync: (Double) -> Writer = { ("bird", .system, nil, $0) }
    let index: (Double) -> Writer = { ("mds_stores", .system, nil, $0) }

    /// Five minutes: who wrote, how much was swapping, and the shape over ten half-minutes.
    func stretch(_ start: Date, _ writers: [Writer], swap: Double = 0, shape: [Double] = Array(repeating: 1, count: 10)) throws {
        let total = shape.reduce(0, +), written = (writers.reduce(0) { $0 + $1.bytes } + swap) * 1.03
        try history.append([sample(start)])
        units += Int(written / 512_000)
        swapouts += UInt64(swap / 16_384)
        let frames = shape.enumerated().map { offset, weight -> NativeFrame in
            let from = start.addingTimeInterval(Double(offset) * 30), part = weight / total
            let sources = (writers + [("macOS kernel", .kernel, nil, swap)]).map {
                ActivitySource(name: $0.name, kind: $0.kind, bundle: $0.bundle, writtenBytes: UInt64($0.bytes * part))
            }
            let block = BlockInterval(device: "demo-ssd", start: from, end: from.addingTimeInterval(30), elapsedSeconds: 30, bytesRead: 0,
                                      bytesWritten: UInt64(written * part), readOperations: 0, writeOperations: 1, sleepGap: false)
            return NativeFrame(time: from.addingTimeInterval(30), intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                               processes: [], block: [block], elapsedSeconds: 30, sleepGap: false, swapOutPages: UInt64(swap * part) / UInt64(getpagesize()),
                               awakeSeconds: 30, sources: sources, attributedWriteBytes: sources.reduce(0) { $0 + $1.writtenBytes })
        }
        try history.append([sample(start.addingTimeInterval(300))], nativeWindow: NativeWindow(frames, cadence: 30))
    }

    for back in (1...13).reversed() {
        let day = try #require(Calendar.current.date(byAdding: .day, value: -back, to: today)), busy = [0.8, 1.2, 0.6, 1.5, 1, 0.4, 0.9][back % 7]
        for hour in [9, 11, 14, 16, 20] {
            try stretch(day.addingTimeInterval(Double(hour) * 3600), [safari(5.2e8 * busy), mail(1.4e8), sync(2.1e8 * busy), index(1.6e8), photos(6e7)])
        }
        if back == 6 {
            for part in 0..<2 { try stretch(day.addingTimeInterval(18.5 * 3600 + Double(part) * 300), [photos(3.4e9), sync(9e8), index(3e8)], swap: 2e8) }
        }
    }
    // Today: ordinary use, then a photo import shortly before now.
    let burst = now.addingTimeInterval(-3000)
    for back in [5400.0, 4500] where burst.addingTimeInterval(-back) > today { try stretch(burst.addingTimeInterval(-back), [safari(4e8), mail(1.2e8), sync(1.5e8)]) }
    try stretch(burst, [photos(4.6e9), safari(3e8), sync(4e8), index(2e8)], swap: 9e8, shape: [0.5, 2, 4, 5, 4.5, 3, 5, 4, 3, 2])
    try stretch(burst.addingTimeInterval(300), [photos(3.1e9), safari(2e8), sync(1.3e9), index(5e8)], swap: 1.6e9, shape: [3, 4, 2, 1, 3, 4, 2, 1, 1, 0.5])
    try stretch(burst.addingTimeInterval(600), [sync(1.1e9), index(7e8), safari(1e8)], shape: [2, 2, 1, 1, 1, 0.5, 0.5, 0.3, 0.2, 0.1])
    try stretch(now.addingTimeInterval(-360), [safari(9e7), mail(2e7), sync(4e7)])
}
