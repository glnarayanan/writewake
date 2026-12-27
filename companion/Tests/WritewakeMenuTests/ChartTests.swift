import Foundation
import Testing
@testable import WritewakeCore
@testable import WritewakeMenu

@MainActor @Test(arguments: [2, 130])
func groupedBarsRememberOtherDiskWrites(count: Int) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory, compactIfNew: true)
    let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-86400)
    let frames = (0..<count).map { index -> NativeFrame in
        let from = start.addingTimeInterval(Double(index * 30)), to = from.addingTimeInterval(30)
        let block = BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                  bytesWritten: 2_000_000, readOperations: 0, writeOperations: 1, sleepGap: false)
        // The fifth writer puts the first point over budget before the top-four cutoff.
        let sources = (0..<(index == 0 ? 5 : 0)).map { ActivitySource(name: "App \($0)", kind: .app, writtenBytes: 450_000) }
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                           processes: [], block: [block], elapsedSeconds: 30, awakeSeconds: 30,
                           sources: sources, attributedWriteBytes: UInt64(sources.count) * 450_000)
    }
    try history.append([], nativeWindow: NativeWindow(frames, cadence: 30))
    let end = start.addingTimeInterval(4 * 3600)
    let result = try Insights(history, directory: directory, now: end).investigate(from: start, to: end)
    let palette = Palette(result)
    let bar = try #require(result.blocks(of: 900).first)
    let parts = TimelineChart.parts(bar, leaders: palette.leaders)
    #expect(parts.map(\.0) == ["SSD total"])
    #expect(parts.map(\.1) == [bar.writtenBytes])
    #expect(TimelineChart(result: result).names.contains("SSD total"))
    #expect(palette.color("SSD total") != palette.color(Palette.other))
}

@MainActor @Test(arguments: ["SSD total", "Everything else", "Memory swapping"])
func chartReservedLabelsStayDistinct(name: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let history = try History(directory: directory, compactIfNew: true)
    let start = Date().addingTimeInterval(-60), end = start.addingTimeInterval(60)
    let frames = [1_000_000, 3_000_000].enumerated().map { index, amount -> NativeFrame in
        let from = start.addingTimeInterval(Double(index * 30)), to = from.addingTimeInterval(30)
        let block = BlockInterval(device: "ssd", start: from, end: to, elapsedSeconds: 30, bytesRead: 0,
                                  bytesWritten: 2_000_000, readOperations: 0, writeOperations: 1, sleepGap: false)
        let app = ActivitySource(name: name, kind: .app, writtenBytes: UInt64(amount))
        return NativeFrame(time: to, intervalStart: from, coverage: ProcessCoverage(), observedProcessWriteBytes: "0",
                           processes: [], block: [block], elapsedSeconds: 30, swapOutPages: 1, awakeSeconds: 30,
                           sources: [app], attributedWriteBytes: UInt64(amount))
    }
    try history.append([], nativeWindow: NativeWindow(frames, cadence: 30))
    let result = try Insights(history, directory: directory, now: end).investigate(from: start, to: end)
    let names = TimelineChart(result: result).names
    #expect(names.count == 4 && Set(names).count == 4)
    let palette = Palette(result)
    let writer = try #require(names.first)
    #expect(palette.color(writer) != palette.color(name))
}
