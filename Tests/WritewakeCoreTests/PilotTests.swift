import Foundation
import Testing
@testable import WritewakeCore

private func clock(_ awake: Double, _ elapsed: Double, boot: String? = "test") -> PilotClock {
    PilotClock(boot: boot, awake: awake, wall: Date(timeIntervalSince1970: elapsed), continuous: elapsed)
}

@Test func pilotFreshnessUsesAwakeTimeAndWakeGrace() {
    let policy = PilotPolicy()
    var health = PilotHealth()
    health.start(clock(100, 100), policy: policy)
    #expect(health.freshness(nil, now: clock(110, 110), limit: policy.nativeFreshness) == "awaiting-first-sample")
    health.persisted(native: true, smart: true, now: clock(110, 110))
    health.lastHeartbeat = clock(120, 120)
    #expect(health.freshness(health.lastNative, now: clock(230, 230), limit: policy.nativeFreshness) == "stale")
    #expect(health.freshness(health.lastSMART, now: clock(230, 230), limit: policy.smartFreshness) == "fresh")
    #expect(health.freshness(health.lastNative, now: clock(121, 8000), limit: policy.nativeFreshness) == "awaiting-after-wake")
    health.lastWakeObservation = clock(121, 8000)
    health.lastHeartbeat = clock(121, 8000)
    #expect(health.freshness(health.lastNative, now: clock(130, 8009), limit: policy.nativeFreshness) == "awaiting-after-wake")
    health.lastHeartbeat = clock(239, 8118)
    #expect(health.freshness(health.lastNative, now: clock(241, 8120), limit: policy.nativeFreshness) == "stale")
    #expect(health.freshness(health.lastNative, now: clock(241, 8120, boot: nil), limit: policy.nativeFreshness) == "unknown-clock")
}

@Test func pilotLatchesAfterThreeUnexpectedStopsAndKeepsCollectionSeparate() {
    let policy = PilotPolicy()
    var health = PilotHealth()
    health.start(clock(100, 100), policy: policy)
    health.lastHeartbeat = clock(100, 100)
    health.smartFailures = 3
    #expect(health.pausedReason == nil)
    for time in [160.0, 220, 280] { health.start(clock(time, time), policy: policy) }
    #expect(health.unexpectedStops.count == 3)
    #expect(health.pausedReason == "Repeated unexpected termination")
    #expect(!health.running)
    var persistence = PilotHealth()
    let before = clock(100, 100)
    persistence.persisted(native: true, smart: false, now: before)
    for _ in 0..<3 { persistence.persistenceFailed("SQLITE_FULL fixture") }
    #expect(persistence.lastNative == before)
    #expect(persistence.lastSMART == nil)
    #expect(persistence.smartFailures == 0)
    #expect(persistence.pausedReason == "Repeated storage persistence failure")
}

@Test func pilotCountsStorageArtifactsAndStopsAtConfiguredSize() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["history.sqlite3", "history.sqlite3-journal", "watch.lock", ".temporary", "diagnostic.log"] {
        try Data(repeating: 0, count: 500).write(to: root.appendingPathComponent(name))
    }
    try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("external"),
                                               withDestinationURL: URL(fileURLWithPath: "/var"))
    let bytes = try PilotHealth.bytes(in: root)
    #expect(bytes >= 2500)
    #expect(bytes < 100_000)
    var policy = PilotPolicy()
    policy.storageStop = bytes
    var health = PilotHealth()
    health.storage(bytes - 1, policy: policy)
    #expect(health.pausedReason == nil)
    health.storage(bytes, policy: policy)
    #expect(health.pausedReason == "Pilot storage stop threshold reached")
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 6)
}

@Test func pilotRejectsWritableParentsLeafSymlinksAndGrantACLs() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let child = root.appendingPathComponent("smartctl")
    try Data("test".utf8).write(to: child)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: child.path)
    #expect(try PilotTrust.validate(child.path, executable: true).hasSuffix("/smartctl"))
    try FileManager.default.setAttributes([.posixPermissions: 0o770], ofItemAtPath: root.path)
    #expect(throws: WritewakeError.self) { try PilotTrust.validate(child.path, executable: true) }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: child)
    #expect(throws: WritewakeError.self) { try PilotTrust.validate(link.path, executable: true) }
    #expect(try PilotTrust.validate(link.path, executable: true, allowLeafSymlink: true).hasSuffix("/smartctl"))
    let acl = Process()
    acl.executableURL = URL(fileURLWithPath: "/bin/chmod")
    acl.arguments = ["+a", "everyone allow read", child.path]
    try acl.run()
    acl.waitUntilExit()
    #expect(acl.terminationStatus == 0)
    #expect(throws: WritewakeError.self) { try PilotTrust.validate(child.path, executable: true) }
}

@Test func darkWakeThenFullWakeRecognizesNewerCommit() throws {
    // Replay the relative wake sequence using seconds in the health sidecar.
    var health = PilotHealth()
    let policy = PilotPolicy()
    let before = clock(100, 200)
    let dark = clock(280, 980.25)
    let wake = clock(310, 1030.75)
    let smart = clock(580, 1300.75)
    let native = clock(700, 1420.75)
    health.start(before, policy: policy)
    health.lastHeartbeat = before
    health.persisted(native: true, smart: true, now: before)
    #expect(health.freshness(health.lastSMART, now: dark, limit: 900) == "awaiting-after-wake")
    health.lastWakeObservation = clock(900000, 3000000, boot: "previous")
    let detectedDark = health.observeWake(at: dark)
    let duplicate = health.observeWake(at: clock(dark.awake + 0.1, dark.continuous! + 0.1))
    #expect(detectedDark && !duplicate)
    health.lastHeartbeat = dark
    health.persisted(native: true, smart: true, now: dark)
    #expect(health.freshness(health.lastSMART, now: dark, limit: 900) == "fresh")
    #expect(health.freshness(health.lastSMART, now: wake, limit: 900) == "awaiting-after-wake")
    let detectedFull = health.observeWake(at: wake)
    #expect(detectedFull)
    health.lastHeartbeat = wake
    health.persistenceFailed("fixture")
    #expect(health.freshness(health.lastSMART, now: smart, limit: 900) == "awaiting-after-wake")
    health.persisted(native: true, smart: true, now: smart)
    health.lastHeartbeat = smart
    #expect(health.freshness(health.lastNative, now: smart, limit: 120) == "fresh")
    health.persisted(native: true, smart: false, now: native)
    health.lastHeartbeat = native
    let saved = try JSON.decoder().decode(PilotHealth.self, from: JSON.encoder().encode(health))
    for offset in [0.0, 75.0] {
        let now = clock(native.awake + offset, native.continuous! + offset)
        #expect(saved.freshness(saved.lastSMART, now: now, limit: policy.smartFreshness) == "fresh")
        #expect(saved.freshness(saved.lastNative, now: now, limit: policy.nativeFreshness) == "fresh")
    }
}

@Test func wakeGraceRequiresOrderedSameBootClocks() {
    var health = PilotHealth()
    health.lastHeartbeat = clock(100, 300)
    health.lastWakeObservation = clock(100, 300)
    let now = clock(110, 310)
    for invalid in [nil, clock(99, 99), clock(105, 305, boot: nil), clock(105, 305, boot: "other"), clock(111, 311)] {
        #expect(health.freshness(invalid, now: now, limit: 120) == "awaiting-after-wake")
    }
    #expect(health.freshness(clock(105, 305), now: now, limit: 120) == "fresh")
    #expect(health.freshness(clock(105, 305), now: clock(225, 425), limit: 120) == "stale")
    #expect(health.freshness(clock(105, 305), now: clock(110, 310, boot: nil), limit: 120) == "unknown-clock")
    #expect(health.freshness(clock(105, 305), now: clock(110, 310, boot: "new"), limit: 120) == "unknown-clock")
}

@Test func failureTimestampOutlivesResetStreakAndLegacyDecode() throws {
    var state = PilotHealth()
    let legacy = try JSON.encoder().encode(state)
    state = try JSON.decoder().decode(PilotHealth.self, from: legacy)
    #expect(state.lastPersistenceFailure == nil)
    let now = Date(timeIntervalSince1970: 1024)
    state.persistenceFailed("fixture", at: now)
    state.persistenceFailures = 0
    state.persistenceIssue = nil
    let restored = try JSON.decoder().decode(PilotHealth.self, from: JSON.encoder().encode(state))
    #expect(restored.lastPersistenceFailure == now)
    #expect(restored.persistenceFailures == 0)
}
