import Foundation
import Testing
@testable import WritewakeCore
@testable import WritewakeCLI

@Test(arguments: [false, true])
func finalFlushUsesFrameHealth(_ failed: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pilot = try PilotSession(PilotState(directory.path, prepare: true))
    let frame = NativeFrame(time: Date(), coverage: ProcessCoverage(), observedProcessWriteBytes: "0", processes: [],
                            block: [], issue: failed ? "device unavailable" : nil)
    var commits = 0
    try flushFinalBatch(pilot, lastFrame: frame, smart: true, replaced: false) { commits += 1 }
    #expect(commits == 1)
    #expect((pilot.health.lastNative == nil) == failed)
    #expect(pilot.health.lastSMART != nil)
}

@Test func finalFlushRecordsFailureBeforeStopping() throws {
    let directory = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let pilot = try PilotSession(PilotState(directory.path, prepare: true))
    #expect(throws: WritewakeError.self) {
        try flushFinalBatch(pilot, lastFrame: nil, smart: true, replaced: false) { throw WritewakeError("fixture full") }
    }
    let saved = try pilot.state.read()
    #expect(!saved.running)
    #expect(saved.persistenceFailures == 1)
    #expect(saved.persistenceIssue == "fixture full")
    #expect(saved.lastSMART == nil && saved.lastNative == nil)
}

@Test func finalFlushDoesNotBlockUpgradeRestart() throws {
    try flushFinalBatch(nil, lastFrame: nil, smart: false, replaced: true) { throw WritewakeError("fixture full") }
}
