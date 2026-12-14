import Foundation
import Testing
import CSQLite
@testable import WritewakeCore

@Test func compactEvidencePreservesBytesAndRejectsCorruptMetadata() throws {
    let raw = Data(("""
    {"frames":2,"start":1.125,"end":42,"reason":"fixture","unknown":"\(String(repeating: "x", count: 4096))"}
    """).utf8)
    let encoded = try EvidenceCodec.pack(raw)
    #expect(encoded.count < raw.count)
    #expect(try EvidenceCodec.unpack(encoded) == raw)
    #expect(try EvidenceCodec.unpack(raw) == raw)
    let small = Data("{}".utf8)
    #expect(try EvidenceCodec.pack(small) == small)
    let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(fields["frames"] as? Int == 2)
    for (name, invalid) in [("length", Int.max as Any), ("length", raw.count - 1),
                            ("_ww", 2), ("digest", "AAAA"), ("packed", "AAAA"), ("frames", 42)] {
        var modified = fields
        modified[name] = invalid
        let corrupt = try JSONSerialization.data(withJSONObject: modified, options: [.sortedKeys])
        #expect(throws: (any Error).self) { try EvidenceCodec.unpack(corrupt) }
    }
}

private func directory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
}

private func sample(_ i: Int) -> StorageSample {
    StorageSample(machine: "test", device: "example", time: Date(timeIntervalSince1970: Double(i)),
                  source: "live", smart: nil)
}

@Test func compactConcurrentReaderHoldsStableSnapshot() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    do {
        let writer = try History(directory: dir, compactIfNew: true)
        #expect(writer.compact)
        try writer.append([sample(1)])
        let reader = try History(reading: dir)
        #expect(try reader.read().count == 1)
        try writer.append([sample(2)])
        #expect(try reader.read().count == 1)
        #expect(try History(reading: dir).read().count == 2)
        #expect(throws: WritewakeError.self) { try reader.append([sample(3)]) }
    }
    #expect(try History(reading: dir).read().count == 2)
    let reopened = try History(directory: dir)
    #expect(reopened.compact)
    #expect(try reopened.integrity())
}

@Test func rollbackReaderRefusesLocalWriteBeforeSQLiteLockAndRecovers() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try History(directory: dir)
    try writer.append([sample(1)])
    do {
        let reader = try History(reading: dir)
        #expect(throws: WritewakeError.self) { try writer.append([sample(2)]) }
        #expect(try reader.read().count == 1)
    }
    try writer.append([sample(2)])
    #expect(try writer.read().count == 2)
    #expect(try !History(directory: dir, compactIfNew: true).compact)
}

@Test func compactWALBackpressureAndRelease() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try History(directory: dir, storageBudgetBytes: 1_000_000, compactIfNew: true)
    try writer.append([sample(0)])
    var committed = 1
    do {
        let reader = try History(reading: dir)
        for i in 1...80 {
            do { try writer.append([sample(i)]) }
            catch {
                #expect(error.localizedDescription.contains("recycle"))
                break
            }
            committed += 1
        }
        #expect(committed > 1 && committed < 81)
        #expect(try reader.read().count == 1)
        #expect(try PilotHealth.bytes(in: dir) < 1_000_000)
    }
    try writer.append([sample(100)])
    #expect(try writer.read().count == committed + 1)
    #expect(try writer.integrity())
}

@Test func compactRejectsUnsafeOrMissingReadSidecars() throws {
    let dir = directory()
    let fm = FileManager.default
    defer { try? fm.removeItem(at: dir) }
    do {
        let db = try History(directory: dir, compactIfNew: true)
        try db.append([sample(0)])
    }
    let shm = dir.appendingPathComponent("history.sqlite3-shm")
    try fm.moveItem(at: shm, to: dir.appendingPathComponent("saved"))
    #expect(throws: WritewakeError.self) { try History(reading: dir) }
    #expect(!fm.fileExists(atPath: shm.path))
    try fm.createSymbolicLink(atPath: shm.path, withDestinationPath: "saved")
    #expect(throws: WritewakeError.self) { try History(reading: dir) }
    #expect(throws: WritewakeError.self) { try History(directory: dir) }
}

@Test func compactOversizedBatchRollsBackAndRecovers() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try History(directory: dir, storageBudgetBytes: 1_000_000, compactIfNew: true)
    try writer.append([sample(0)])
    #expect(throws: WritewakeError.self) { try writer.append((1...400).map(sample)) }
    #expect(try writer.read().count == 1)
    try writer.append([sample(401)])
    #expect(try writer.read().count == 2)
    #expect(try writer.integrity())
}

@Test func invalidEvidenceDoesNotPublishConvertedCopy() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let writer = try History(directory: dir)
    try writer.append([sample(0)])
    var handle: OpaquePointer?
    let path = dir.appendingPathComponent("history.sqlite3").path
    try #require(sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    defer { sqlite3_close(handle) }
    try #require(sqlite3_exec(handle, "INSERT INTO native_windows(timestamp,payload) VALUES(0,x'00')", nil,nil,nil) == SQLITE_OK)
    let copy = dir.appendingPathComponent("copy")
    #expect(throws: (any Error).self) { try writer.backup(to: copy, format: .compact) }
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(try writer.read().count == 1)
}

@Test func compactMainFileCapAndReuse() throws {
    let dir = directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    do {
        let writer = try History(directory: dir, storageBudgetBytes: 512_000, compactIfNew: true)
        var rows = 0
        for i in 0..<100 {
            do { try writer.append((i*50..<(i+1)*50).map(sample)) }
            catch {
                #expect(error.localizedDescription.lowercased().contains("full"))
                break
            }
            rows += 50
        }
        #expect(rows > 0 && rows < 5000)
        #expect(try writer.read().count == rows)
        #expect(try writer.integrity())
    }
    let reopened = try History(directory: dir, storageBudgetBytes: 1_000_000)
    try reopened.append([sample(6000)])
    #expect(try reopened.integrity())
}
