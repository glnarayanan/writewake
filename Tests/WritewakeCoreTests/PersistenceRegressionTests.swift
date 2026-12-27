import CSQLite
import Foundation
import Testing
@testable import WritewakeCore

@Test(arguments: ["measurements", "metadata"])
func pruneRollsBackOnRollupReadFailure(_ table: String) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try History(directory: dir)
    let date = Date(timeIntervalSince1970: 1)
    let frame = NativeFrame(time: date, coverage: ProcessCoverage(), observedProcessWriteBytes: "0", processes: [], block: [])
    let sample = StorageSample(machine: "m", device: "d", time: date, source: "live", smart: nil)
    try writer.append([sample], nativeWindow: NativeWindow([frame]))
    var handle: OpaquePointer?
    try #require(sqlite3_open_v2(dir.appendingPathComponent("history.sqlite3").path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    // ABS(INT64_MIN) fails at step time after the DELETE, not at prepare time.
    let fault = table == "measurements"
        ? "SELECT abs(-9223372036854775808) AS machine, device, source, timestamp FROM original"
        : "SELECT 'smart_rollup:m:d' AS key, abs(-9223372036854775808) AS value"
    let sql = "ALTER TABLE \(table) RENAME TO original; CREATE VIEW \(table) AS \(fault);"
    try #require(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
    do {
        try writer.pruneDiagnostics()
        Issue.record("Rollup unexpectedly succeeded after a read error")
    } catch {
        #expect(error.localizedDescription.contains("integer overflow"))
    }
    #expect(try writer.latestNativeWindow()?.end == date)
}
