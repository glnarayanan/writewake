import CSQLite
import Darwin
import Foundation

public enum JSON {
    public static func encoder() -> JSONEncoder {
        let result = JSONEncoder()
        result.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        result.dateEncodingStrategy = .millisecondsSince1970
        return result
    }

    public static func decoder() -> JSONDecoder {
        let result = JSONDecoder()
        result.dateDecodingStrategy = .millisecondsSince1970
        return result
    }
}

public struct HistoryExport: Codable {
    public let version: Int
    public let measurements: [StorageSample]

    public init(_ measurements: [StorageSample]) {
        self.version = 1
        self.measurements = measurements
    }
}

public final class History {
    private let db: OpaquePointer
    public let machine: String
    public let salt: String
    public let compact: Bool
    private let filename: String
    private var snapshot: RollbackLease?
    private var walLimit = 0

    private func writeLease() throws -> RollbackLease? {
        guard sqlite3_db_readonly(db, "main") == 0 else { throw WritewakeError("Read-only history") }
        if !compact { return try RollbackLease(filename, reading: false) }
        if sqlite3_get_autocommit(db) != 0 {
            try Self.checkPrivate(filename + "-shm", isDirectory: false)
            try StorageMode.checkPressure(db, path: filename, limit: walLimit)
        }
        return nil
    }

    private func evidence<T: Encodable>(_ value: T) throws -> Data {
        let raw = try JSON.encoder().encode(value)
        return compact ? try EvidenceCodec.pack(raw) : raw
    }

    private static func requireUnusedSidecars(_ path: String) throws {
        for suffix in ["-journal", "-wal", "-shm"] {
            var info = stat()
            guard lstat(path + suffix, &info) != 0, errno == ENOENT else {
                throw WritewakeError("SQLite recovery files at destination. Preserve them and verify the database path.")
            }
        }
    }

    // Only a genuinely absent history permits first-run discovery. Never recover
    // from an unsafe path, unreadable database or schema error with a new salt.
    public static func existing(in directory: URL) throws -> History? {
        guard geteuid() != 0, geteuid() == getuid() else {
            throw WritewakeError("Run discovery as the regular account that owns the history")
        }
        func exists(_ path: String) throws -> Bool {
            var info = stat()
            if lstat(path, &info) == 0 { return true }
            if errno == ENOENT { return false }
            throw WritewakeError("Cannot inspect history. Check --state and its permissions.")
        }
        guard try exists(directory.path) else { return nil }
        try checkPrivate(directory.path, isDirectory: true)
        let path = directory.appendingPathComponent("history.sqlite3").path
        if try exists(path) { return try History(reading: directory) }
        for suffix in ["-journal", "-wal", "-shm"] where try exists(path + suffix) {
            throw WritewakeError("History file missing beside SQLite recovery files. Verify --state and your backup.")
        }
        return nil
    }

    // Opening a query must never create state, change journaling or run migrations.
    public init(reading directory: URL) throws {
        guard geteuid() != 0, geteuid() == getuid() else {
            throw WritewakeError("Read history from the regular account that owns it")
        }
        var attributes = stat()
        if lstat(directory.appendingPathComponent("history.sqlite3").path, &attributes) != 0 && errno == ENOENT {
            throw WritewakeError("No history found. Check --state or use writewake setup to start collecting.")
        }
        try Self.checkPrivate(directory.path, isDirectory: true)
        guard let resolved = realpath(directory.path, nil) else {
            throw WritewakeError("Cannot resolve history directory")
        }
        defer { free(resolved) }
        let path = String(cString: resolved) + "/history.sqlite3"
        try Self.checkPrivate(path, isDirectory: false)
        for suffix in ["-journal", "-wal", "-shm"] {
            try Self.checkPrivate(path + suffix, isDirectory: false, allowMissing: true)
        }
        filename = path
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let connection = handle else {
            if let handle { sqlite3_close(handle) }
            throw WritewakeError("Cannot open history for reading")
        }
        do {
            sqlite3_busy_timeout(connection, 1500)
            let wal = try StorageMode.walHeader(connection)
            if wal {
                // Require the writer's existing sidecars before SQLite enters WAL.
                try Self.checkPrivate(path + "-wal", isDirectory: false)
                try Self.checkPrivate(path + "-shm", isDirectory: false)
            } else {
                snapshot = try RollbackLease(path, reading: true)
            }
            try Self.execute(connection, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; BEGIN;")
            compact = try Self.statement(connection, "PRAGMA user_version") { query in
                guard sqlite3_step(query) == SQLITE_ROW else { throw Self.error(connection) }
                let version = sqlite3_column_int(query, 0)
                guard version == 6 || (version == 5 && !wal) else {
                    throw WritewakeError("Reading requires schema 5 (rollback) or 6. Verify history format and backup.")
                }
                return version == 6
            }
            machine = try Self.readIdentity(connection, key: "machine")
            salt = try Self.readIdentity(connection, key: "salt")
            guard !machine.isEmpty, !salt.isEmpty else {
                throw WritewakeError("History identity is incomplete. Check your backup.")
            }
            db = connection
        } catch {
            sqlite3_close(connection)
            throw error
        }
    }

    public func overviewSamples(since: Date) throws -> [StorageSample] {
        // Include the last record for inactive devices and one import for checkpoint-only devices.
        try Self.statement(db, """
            SELECT payload FROM measurements WHERE id IN (
              SELECT id FROM measurements WHERE source='live' AND timestamp>=?
              UNION SELECT max(id) FROM measurements GROUP BY machine,device,source='live'
            ) ORDER BY id
            """) { query in
            guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            return try Self.decodeRows(query, as: StorageSample.self)
        }
    }

    public func recentAnomalies(since: Date) throws -> [IncidentReference] {
        try Self.statement(db, """
            SELECT id,timestamp,json_extract(CAST(payload AS TEXT),'$.reason')
            FROM anomalies WHERE timestamp>=? ORDER BY timestamp DESC LIMIT 3
            """) { query in
            guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            return try Self.references(query)
        }
    }

    private static func references(_ query: OpaquePointer) throws -> [IncidentReference] {
        var results = [IncidentReference]()
        while true {
            switch sqlite3_step(query) {
            case SQLITE_ROW:
                guard let id = UUID(uuidString: string(query)) else { throw WritewakeError("Could not read history rows") }
                results.append(IncidentReference(id: id, time: Date(timeIntervalSince1970: sqlite3_column_double(query, 1)),
                                                 disposition: sqlite3_column_text(query, 2).map { String(cString: $0) } ?? "Unknown"))
            case SQLITE_DONE: return results
            default: throw WritewakeError("Could not read history rows")
            }
        }
    }

    public init(directory: URL, storageBudgetBytes: Int = 100_000_000, compactIfNew: Bool = false) throws {
        guard (512_000...2_000_000_000).contains(storageBudgetBytes) else {
            throw WritewakeError("Storage budget must be 512,000–2,000,000,000 bytes")
        }
        guard geteuid() != 0, geteuid() == getuid() else {
            throw WritewakeError("Use a regular user account for writewake history")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Self.checkPrivate(directory.path, isDirectory: true)
        guard let resolved = realpath(directory.path, nil) else {
            throw WritewakeError("Could not resolve history directory")
        }
        defer { free(resolved) }
        let filename = String(cString: resolved) + "/history.sqlite3"
        self.filename = filename
        let lease = try RollbackLease(filename, reading: false)
        defer { withExtendedLifetime(lease) {} }
        var existing = stat()
        if lstat(filename, &existing) != 0 && errno == ENOENT {
            try Self.requireUnusedSidecars(filename)
        }
        let fd = open(filename, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        if fd >= 0 {
            close(fd)
        } else if errno != EEXIST {
            throw WritewakeError("Could not create history database")
        }
        for path in [filename, filename + "-journal", filename + "-wal", filename + "-shm"] {
            try Self.checkPrivate(path, isDirectory: false, allowMissing: path != filename)
        }

        var connection: OpaquePointer?
        let rc = sqlite3_open_v2(filename, &connection,
                                 SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil)
        guard rc == SQLITE_OK, let connection else {
            let detail = connection.map { String(cString: sqlite3_errmsg($0)) } ?? String(rc)
            if let connection { sqlite3_close(connection) }
            throw WritewakeError("Could not open SQLite history: " + detail)
        }
        sqlite3_busy_timeout(connection, 5000)
        do {
            try Self.execute(connection, "PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL;")
            if fd >= 0 {
                try Self.execute(connection, "PRAGMA page_size=1024;")
            }
            try Self.execute(connection, "BEGIN IMMEDIATE;")
            let version = try Self.statement(connection, "PRAGMA user_version") { query -> Int32 in
                guard sqlite3_step(query) == SQLITE_ROW else { throw Self.error(connection) }
                return sqlite3_column_int(query, 0)
            }
            switch version {
            case 0:
                try Self.statement(connection, "SELECT 1 FROM sqlite_master LIMIT 1") { query in
                    guard sqlite3_step(query) == SQLITE_DONE else {
                        throw WritewakeError("Unversioned database already contains objects. Verify --state.")
                    }
                }
                try Self.execute(connection, """
                    CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    CREATE TABLE IF NOT EXISTS measurements(
                      id INTEGER PRIMARY KEY, machine TEXT NOT NULL, device TEXT NOT NULL,
                      source TEXT NOT NULL, timestamp REAL NOT NULL, payload BLOB NOT NULL,
                      UNIQUE(machine, device, source, timestamp));
                    CREATE INDEX IF NOT EXISTS history_by_time ON measurements(timestamp);
                    PRAGMA user_version=1;
                    """)
            case 1, 2, 3, 4, 5, 6: break
            default: throw WritewakeError("Unsupported history schema version \(version)")
            }
            if version < 2 {
                try Self.execute(connection, """
                    CREATE TABLE IF NOT EXISTS anomalies(
                      id TEXT PRIMARY KEY, timestamp REAL NOT NULL, payload BLOB NOT NULL);
                    PRAGMA user_version=2;
                    """)
            }
            if version < 3 {
                try Self.execute(connection, """
                    CREATE TABLE IF NOT EXISTS native_windows(
                      id INTEGER PRIMARY KEY, timestamp REAL NOT NULL, payload BLOB NOT NULL);
                    PRAGMA user_version=3;
                    """)
            }
            if version < 4 {
                try Self.execute(connection, """
                    CREATE TABLE IF NOT EXISTS incidents(
                      id TEXT PRIMARY KEY, anomaly TEXT, timestamp REAL NOT NULL, payload BLOB NOT NULL);
                    CREATE INDEX IF NOT EXISTS incident_by_anomaly ON incidents(anomaly);
                    CREATE INDEX IF NOT EXISTS incident_by_time ON incidents(timestamp);
                    CREATE TABLE IF NOT EXISTS capture_attempts(
                      id TEXT PRIMARY KEY, timestamp REAL NOT NULL);
                    CREATE INDEX IF NOT EXISTS attempts_by_time ON capture_attempts(timestamp);
                    CREATE INDEX IF NOT EXISTS window_by_time ON native_windows(timestamp);
                    CREATE INDEX IF NOT EXISTS anomaly_by_time ON anomalies(timestamp);
                    PRAGMA user_version=4;
                    """)
            }
            if version < 5 {
                try Self.execute(connection, """
                    CREATE TABLE IF NOT EXISTS anomaly_followups(
                      id TEXT PRIMARY KEY REFERENCES anomalies(id) ON DELETE CASCADE,
                      timestamp REAL NOT NULL, payload BLOB NOT NULL);
                    PRAGMA user_version=5;
                    """)
            }
            // Commit new identifiers with the schema. Never silently re-key existing evidence.
            if version == 0 {
                machine = try Self.identity(connection, key: "machine")
                salt = try Self.identity(connection, key: "salt")
            } else {
                machine = try Self.readIdentity(connection, key: "machine")
                salt = try Self.readIdentity(connection, key: "salt")
            }
            guard !machine.isEmpty, !salt.isEmpty else {
                throw WritewakeError("History identity is incomplete. Check your backup.")
            }
            compact = version == 6 || (version == 0 && compactIfNew)
            if version == 0 && compact { try Self.execute(connection, "PRAGMA user_version=6;") }
            try Self.execute(connection, "COMMIT; PRAGMA foreign_keys=ON;")
            let pageSize = try Self.statement(connection, "PRAGMA page_size") { query -> Int32 in
                guard sqlite3_step(query) == SQLITE_ROW else { throw Self.error(connection) }
                return sqlite3_column_int(query, 0)
            }
            guard pageSize > 0 else { throw WritewakeError("Invalid SQLite page size") }
            if compact {
                walLimit = storageBudgetBytes * 6 / 100
                try Self.statement(connection, "PRAGMA journal_mode=WAL") { query in
                    guard sqlite3_step(query) == SQLITE_ROW, Self.string(query) == "wal" else {
                        throw WritewakeError("Compact history requires a local filesystem supporting SQLite WAL")
                    }
                }
                try StorageMode.enableWAL(connection, pageSize: Int(pageSize), budget: storageBudgetBytes)
                try Self.execute(connection, "PRAGMA synchronous=FULL; PRAGMA journal_size_limit=\(walLimit / 2); SELECT count(*) FROM metadata;")
            } else {
                try Self.execute(connection, "PRAGMA journal_mode=DELETE;")
            }
            try Self.statement(connection, "PRAGMA synchronous") { query in
                guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_int(query, 0) == 2 else {
                    throw WritewakeError("History requires SQLite FULL synchronization")
                }
            }
            let pages = storageBudgetBytes * (compact ? 84 : 48) / 100 / Int(pageSize)
            try Self.statement(connection, "PRAGMA max_page_count=\(pages)") { query in
                guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_int64(query, 0) <= pages else {
                    throw WritewakeError("History exceeds main database allowance. Review retention and storage budget.")
                }
            }
        } catch {
            try? Self.execute(connection, "ROLLBACK;")
            sqlite3_close(connection)
            throw error
        }
        db = connection
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    public func append(_ measurements: [StorageSample], nativeWindow: NativeWindow? = nil,
                       followups: [(ids: [UUID], frame: NativeFrame)] = []) throws -> Int {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.execute(db, "BEGIN IMMEDIATE;")
        do {
            var inserted = 0
            var batchBytes = 0
            try Self.statement(db, """
                INSERT INTO measurements(machine,device,source,timestamp,payload) VALUES(?,?,?,?,?)
                ON CONFLICT(machine,device,source,timestamp) DO NOTHING
                """) { query in
                for measurement in measurements {
                    guard measurement.time.timeIntervalSince1970.isFinite,
                          !measurement.machine.isEmpty, !measurement.device.isEmpty,
                          !measurement.source.isEmpty else { throw WritewakeError("Incomplete history identity") }
                    let payload = try JSON.encoder().encode(measurement)
                    if compact {
                        batchBytes += payload.count + measurement.machine.utf8.count
                            + measurement.device.utf8.count + measurement.source.utf8.count + 128
                        guard batchBytes <= walLimit / 2 else {
                            throw WritewakeError("Measurement batch exceeds WAL reserve. Split the import or review storage budget.")
                        }
                    }
                    try Self.bind(query, 1, measurement.machine)
                    try Self.bind(query, 2, measurement.device)
                    try Self.bind(query, 3, measurement.source)
                    guard sqlite3_bind_double(query, 4, measurement.time.timeIntervalSince1970) == SQLITE_OK else {
                        throw Self.error(db)
                    }
                    let status = payload.withUnsafeBytes {
                        sqlite3_bind_blob(query, 5, $0.baseAddress, Int32($0.count), Self.transient)
                    }
                    guard status == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
                    if sqlite3_changes(db) == 0 {
                        guard try matchesExisting(measurement, payload: payload) else {
                            throw WritewakeError("Conflicting measurements share a timestamp and identity")
                        }
                    } else {
                        inserted += 1
                    }
                    sqlite3_reset(query)
                    sqlite3_clear_bindings(query)
                }
            }
            if let nativeWindow {
                try Self.statement(db, "INSERT INTO native_windows(timestamp,payload) VALUES(?,?)") { query in
                    try Self.bindPayload(query, time: nativeWindow.end, bytes: evidence(nativeWindow))
                }
            }
            for followup in followups { try insertFollowups(followup.ids, frame: followup.frame) }
            try Self.execute(db, "COMMIT;")
            return inserted
        } catch {
            try? Self.execute(db, "ROLLBACK;")
            throw error
        }
    }

    private func matchesExisting(_ measurement: StorageSample, payload: Data) throws -> Bool {
        try Self.statement(db, """
            SELECT payload FROM measurements WHERE machine=? AND device=? AND source=? AND timestamp=?
            """) { query in
            try Self.bind(query, 1, measurement.machine)
            try Self.bind(query, 2, measurement.device)
            guard try Self.bindAndMatch(query, measurement, payload: payload) else { return false }
            return true
        }
    }

    private static func bindAndMatch(_ query: OpaquePointer, _ measurement: StorageSample, payload: Data) throws -> Bool {
        try bind(query, 3, measurement.source)
        guard sqlite3_bind_double(query, 4, measurement.time.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_step(query) == SQLITE_ROW else { return false }
        return payload == blob(query)
    }

    public func read(device: String? = nil) throws -> [StorageSample] {
        let sql = device == nil ? "SELECT payload FROM measurements ORDER BY id"
            : "SELECT payload FROM measurements WHERE device=? ORDER BY id"
        return try Self.statement(db, sql) { query in
            if let device { try Self.bind(query, 1, device) }
            var output: [StorageSample] = []
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW:
                    output.append(try JSON.decoder().decode(StorageSample.self, from: Self.blob(query)))
                case SQLITE_DONE: return output
                default: throw Self.error(db)
                }
            }
        }
    }

    public func latestNativeWindow() throws -> NativeWindow? {
        try Self.statement(db, "SELECT payload FROM native_windows ORDER BY id DESC LIMIT 1") { query in
            switch sqlite3_step(query) {
            case SQLITE_ROW: return try JSON.decoder().decode(NativeWindow.self, from: EvidenceCodec.unpack(Self.blob(query)))
            case SQLITE_DONE: return nil
            default: throw Self.error(db)
            }
        }
    }

    public func record(_ anomaly: Anomaly) throws {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.statement(db, "INSERT INTO anomalies VALUES(?,?,?)") { query in
            try Self.bind(query, 1, anomaly.id.uuidString)
            try Self.bindPayload(query, time: anomaly.end, bytes: evidence(anomaly), firstIndex: 2)
        }
    }

    private static func bindPayload(_ query: OpaquePointer, time: Date, bytes: Data, firstIndex: Int32 = 1) throws {
        let status = bytes.withUnsafeBytes {
            sqlite3_bind_blob(query, firstIndex + 1, $0.baseAddress, Int32($0.count), transient)
        }
        guard sqlite3_bind_double(query, firstIndex, time.timeIntervalSince1970) == SQLITE_OK,
              status == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else {
            if let db = sqlite3_db_handle(query) { throw error(db) }
            throw WritewakeError("SQLite write failed")
        }
    }

    public func anomalies() throws -> [Anomaly] {
        try Self.statement(db, "SELECT payload FROM anomalies ORDER BY timestamp DESC LIMIT 100") { query in
            var rows: [Anomaly] = []
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW: rows.append(try JSON.decoder().decode(Anomaly.self, from: EvidenceCodec.unpack(Self.blob(query))))
                case SQLITE_DONE: return rows
                default: throw Self.error(db)
                }
            }
        }
    }

    public func anomaly(_ id: UUID) throws -> Anomaly? {
        try Self.statement(db, "SELECT payload FROM anomalies WHERE id=?") { query in
            try Self.bind(query, 1, id.uuidString)
            switch sqlite3_step(query) {
            case SQLITE_ROW: return try JSON.decoder().decode(Anomaly.self, from: EvidenceCodec.unpack(Self.blob(query)))
            case SQLITE_DONE: return nil
            default: throw Self.error(db)
            }
        }
    }

    public func windows(since: Date, limit: Int = 2016) throws -> [NativeWindow] {
        try Self.statement(db, "SELECT payload FROM native_windows WHERE timestamp>=? ORDER BY timestamp DESC LIMIT ?") { query in
            guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_bind_int(query, 2, Int32(max(1, min(10080, limit)))) == SQLITE_OK else { throw Self.error(db) }
            return try Self.decodeRows(query, as: NativeWindow.self)
        }
    }

    public func recordFollowups(_ ids: [UUID], frame: NativeFrame) throws {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.execute(db, "BEGIN IMMEDIATE;")
        do {
            try insertFollowups(ids, frame: frame)
            try Self.execute(db, "COMMIT;")
        } catch {
            try? Self.execute(db, "ROLLBACK;")
            throw error
        }
    }

    private func insertFollowups(_ ids: [UUID], frame: NativeFrame) throws {
        let payload = try evidence(frame)
        for id in ids {
            try Self.statement(db, "INSERT OR IGNORE INTO anomaly_followups VALUES(?,?,?)") { query in
                try Self.bind(query, 1, id.uuidString)
                try Self.bindPayload(query, time: frame.time, bytes: payload, firstIndex: 2)
            }
        }
    }

    /// Rule hits without their evidence, which can be large.
    public func anomalyMarks(since: Date) throws -> [IncidentReference] {
        try Self.statement(db, """
            SELECT id,timestamp,json_extract(CAST(payload AS TEXT),'$.reason')
            FROM anomalies WHERE timestamp>=? ORDER BY timestamp
            """) { query in
            guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            return try Self.references(query)
        }
    }

    /// Anomalies recorded in a period, with their frames, for reconstructing its timeline.
    public func anomalies(from: Date, to: Date) throws -> [Anomaly] {
        try rows("SELECT payload FROM anomalies WHERE timestamp BETWEEN ? AND ? ORDER BY timestamp", from, to)
    }

    public func followups(from: Date, to: Date) throws -> [NativeFrame] {
        try rows("SELECT payload FROM anomaly_followups WHERE timestamp BETWEEN ? AND ? ORDER BY timestamp", from, to)
    }

    private func rows<T: Decodable>(_ sql: String, _ from: Date, _ to: Date) throws -> [T] {
        try Self.statement(db, sql) { query in
            guard sqlite3_bind_double(query, 1, from.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_bind_double(query, 2, to.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            return try Self.decodeRows(query, as: T.self)
        }
    }

    public func samples(since: Date) throws -> [StorageSample] {
        // One earlier row per drive anchors its first interval. A row saved under a wrong date hides nothing else.
        try Self.statement(db, """
            SELECT payload FROM measurements WHERE source='live' AND (timestamp>=?1 OR id IN
              (SELECT id FROM (SELECT id,max(timestamp) FROM measurements WHERE source='live' AND timestamp<?1
                GROUP BY machine,device))) ORDER BY id
            """) { query in
            guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            return try Self.decodeRows(query, as: StorageSample.self)
        }
    }

    public func followup(_ id: UUID) throws -> NativeFrame? {
        try Self.statement(db, "SELECT payload FROM anomaly_followups WHERE id=?") { query in
            try Self.bind(query, 1, id.uuidString)
            return try Self.decodeRows(query, as: NativeFrame.self).first
        }
    }

    public func incidentReferences() throws -> [IncidentReference] {
        try Self.statement(db, """
            SELECT id, timestamp, 0, json_extract(CAST(payload AS TEXT), '$.reason') FROM anomalies
            UNION ALL
            SELECT id, timestamp, 1, payload FROM incidents
            ORDER BY 2 DESC, 1 LIMIT 100
            """) { query in
            var rows: [IncidentReference] = []
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW:
                    guard let id = UUID(uuidString: Self.string(query)) else { throw Self.error(db) }
                    let time = Date(timeIntervalSince1970: sqlite3_column_double(query, 1))
                    let text: String
                    if sqlite3_column_int(query, 2) == 1 {
                        text = try JSON.decoder().decode(Incident.self, from: Self.blob(query, index: 3)).disposition
                    } else {
                        text = sqlite3_column_text(query, 3).map { String(cString: $0) } ?? "Unknown"
                    }
                    rows.append(IncidentReference(id: id, time: time, disposition: text))
                case SQLITE_DONE: return rows
                default: throw Self.error(db)
                }
            }
        }
    }

    public func incidents(id: UUID? = nil, anomaly: UUID? = nil) throws -> [Incident] {
        let sql: String
        if id != nil { sql = "SELECT payload FROM incidents WHERE id=?" }
        else if anomaly != nil { sql = "SELECT payload FROM incidents WHERE anomaly=? ORDER BY timestamp DESC LIMIT 20" }
        else { sql = "SELECT payload FROM incidents ORDER BY timestamp DESC LIMIT 100" }
        return try Self.statement(db, sql) { query in
            if let key = id ?? anomaly { try Self.bind(query, 1, key.uuidString) }
            return try Self.decodeRows(query, as: Incident.self)
        }
    }

    public func recordIncident(_ incident: Incident) throws {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.statement(db, """
            INSERT INTO incidents(id,anomaly,timestamp,payload) VALUES(?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET payload=excluded.payload
            """) { query in
            try Self.bind(query, 1, incident.id.uuidString)
            if let anomaly = incident.anomalyID { try Self.bind(query, 2, anomaly.uuidString) }
            else if sqlite3_bind_null(query, 2) != SQLITE_OK { throw Self.error(db) }
            try Self.bindPayload(query, time: incident.time, bytes: JSON.encoder().encode(incident), firstIndex: 3)
        }
    }

    public func beginCapture(_ incident: Incident, automatic: Bool, policy: CapturePolicy,
                             battery: Bool?) throws -> String? {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.execute(db, "BEGIN IMMEDIATE;")
        do {
            let denied: String?
            if automatic {
                let since = incident.time.addingTimeInterval(-86400)
                let attempts = try Self.statement(db, """
                    SELECT timestamp FROM capture_attempts WHERE timestamp>=? ORDER BY timestamp DESC LIMIT 101
                    """) { query in
                    guard sqlite3_bind_double(query, 1, since.timeIntervalSince1970) == SQLITE_OK else {
                        throw Self.error(db)
                    }
                    var output: [Date] = []
                    while true {
                        switch sqlite3_step(query) {
                        case SQLITE_ROW: output.append(Date(timeIntervalSince1970: sqlite3_column_double(query, 0)))
                        case SQLITE_DONE: return output
                        default: throw Self.error(db)
                        }
                    }
                }
                denied = policy.suppression(now: incident.time, attempts: attempts, paused: try diagnosticsPaused(),
                                            battery: battery)
                if denied == nil {
                    try Self.statement(db, "INSERT INTO capture_attempts VALUES(?,?)") { query in
                        try Self.bind(query, 1, incident.id.uuidString)
                        guard sqlite3_bind_double(query, 2, incident.time.timeIntervalSince1970) == SQLITE_OK,
                              sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
                    }
                }
            } else { denied = nil }
            try recordIncident(denied.map {
                Incident(id: incident.id, time: incident.time, anomalyID: incident.anomalyID, disposition: $0)
            } ?? incident)
            try Self.execute(db, "COMMIT;")
            return denied
        } catch {
            try? Self.execute(db, "ROLLBACK;")
            throw error
        }
    }

    public func setDiagnosticsPaused(_ paused: Bool) throws {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        try Self.statement(db, """
            INSERT INTO metadata VALUES('diagnostics_paused',?)
            ON CONFLICT(key) DO UPDATE SET value=excluded.value
            """) { query in
            try Self.bind(query, 1, paused ? "1" : "0")
            guard sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
        }
    }

    public func diagnosticsPaused() throws -> Bool {
        try Self.statement(db, "SELECT value FROM metadata WHERE key='diagnostics_paused'") { query in
            switch sqlite3_step(query) {
            case SQLITE_ROW: return Self.string(query) == "1"
            case SQLITE_DONE: return false
            default: throw Self.error(db)
            }
        }
    }

    // Imported checkpoints are never pruned. Live SMART samples are rolled up, never deleted outright.
    // Above 75% of the main file allowance, retention shrinks to one day so the watcher
    // recovers space by itself instead of filling the file and pausing.
    public func pruneDiagnostics(now: Date = Date(), retentionDays: Int = 30) throws {
        let lease = try writeLease()
        defer { withExtendedLifetime(lease) {} }
        guard (1...365).contains(retentionDays) else { throw WritewakeError("Invalid diagnostic retention") }
        let days = try underPressure() ? 1 : retentionDays
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        try Self.execute(db, "BEGIN IMMEDIATE;")
        do {
            for table in ["native_windows", "incidents", "anomalies", "capture_attempts"] {
                let condition = table == "anomalies"
                    ? "timestamp < ? AND id NOT IN (SELECT anomaly FROM incidents WHERE anomaly IS NOT NULL)"
                    : "timestamp < ?"
                try Self.statement(db, "DELETE FROM \(table) WHERE rowid IN (SELECT rowid FROM \(table) WHERE \(condition) LIMIT 64)") { query in
                    guard sqlite3_bind_double(query, 1, cutoff.timeIntervalSince1970) == SQLITE_OK,
                          sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
                }
            }
            try rollUpSMART(before: cutoff)
            try Self.execute(db, "COMMIT;")
        } catch {
            try? Self.execute(db, "ROLLBACK;")
            throw error
        }
    }

    func underPressure() throws -> Bool {
        func value(_ pragma: String) throws -> Int64 {
            try Self.statement(db, "PRAGMA " + pragma) { query in
                guard sqlite3_step(query) == SQLITE_ROW else { throw Self.error(db) }
                return sqlite3_column_int64(query, 0)
            }
        }
        let used = try value("page_count") - value("freelist_count")
        return used * 4 >= (try value("max_page_count")) * 3
    }

    // Merge adjacent clean live intervals inside one UTC hour, keeping the first and last
    // sample of each hour. Cumulative counters keep every hour-aligned total exact.
    // A flagged interval (gap, sleep, reboot, session change, reset) keeps both endpoints.
    private func rollUpSMART(before cutoff: Date) throws {
        let series: [(String, String)] = try Self.statement(db, """
            SELECT DISTINCT machine,device FROM measurements WHERE source='live' AND timestamp<?
            """) { query in
            guard sqlite3_bind_double(query, 1, cutoff.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
            var output: [(String, String)] = []
            while true {
                switch sqlite3_step(query) {
                case SQLITE_ROW:
                    output.append((Self.string(query), sqlite3_column_text(query, 1).map { String(cString: $0) } ?? ""))
                case SQLITE_DONE: return output
                default: throw Self.error(db)
                }
            }
        }
        for (machine, device) in series {
            let key = "smart_rollup:" + machine + ":" + device
            let mark = try Self.statement(db, "SELECT value FROM metadata WHERE key=?") { query -> Double in
                try Self.bind(query, 1, key)
                switch sqlite3_step(query) {
                case SQLITE_ROW: return Double(Self.string(query)) ?? -.infinity
                case SQLITE_DONE: return -.infinity
                default: throw Self.error(db)
                }
            }
            let rows: [(id: Int64, sample: StorageSample)] = try Self.statement(db, """
                SELECT id,payload FROM measurements WHERE machine=? AND device=? AND source='live'
                AND timestamp>=? AND timestamp<? ORDER BY timestamp LIMIT 2000
                """) { query in
                try Self.bind(query, 1, machine)
                try Self.bind(query, 2, device)
                guard sqlite3_bind_double(query, 3, mark) == SQLITE_OK,
                      sqlite3_bind_double(query, 4, cutoff.timeIntervalSince1970) == SQLITE_OK else { throw Self.error(db) }
                var output: [(Int64, StorageSample)] = []
                while true {
                    switch sqlite3_step(query) {
                    case SQLITE_ROW:
                        output.append((sqlite3_column_int64(query, 0),
                                       try JSON.decoder().decode(StorageSample.self, from: Self.blob(query, index: 1))))
                    case SQLITE_DONE: return output
                    default: throw Self.error(db)
                    }
                }
            }
            guard let first = rows.first, let last = rows.last else { continue }
            func clean(_ a: StorageSample, _ b: StorageSample) -> Bool {
                Interval(a, b).map { $0.flags.isEmpty && $0.writeBytes != nil } ?? false
            }
            func hour(_ sample: StorageSample) -> Double { (sample.time.timeIntervalSince1970 / 3600).rounded(.down) }
            var kept = first
            var candidate: (id: Int64, sample: StorageSample)?
            var deleted: [Int64] = []
            var changed: [Int64: StorageSample] = [:]
            for row in rows.dropFirst() {
                guard let middle = candidate else { candidate = row; continue }
                if hour(kept.sample) == hour(row.sample), clean(kept.sample, middle.sample), clean(middle.sample, row.sample) {
                    deleted.append(middle.id)
                    changed[middle.id] = nil
                    var merged = row
                    merged.sample.expectedInterval = row.sample.time.timeIntervalSince(kept.sample.time)
                    changed[row.id] = merged.sample
                    candidate = merged
                } else {
                    kept = middle
                    candidate = row
                }
            }
            for id in deleted {
                try Self.statement(db, "DELETE FROM measurements WHERE id=?") { query in
                    guard sqlite3_bind_int64(query, 1, id) == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
                }
            }
            for (id, sample) in changed {
                try Self.statement(db, "UPDATE measurements SET payload=? WHERE id=?") { query in
                    let payload = try JSON.encoder().encode(sample)
                    let status = payload.withUnsafeBytes {
                        sqlite3_bind_blob(query, 1, $0.baseAddress, Int32($0.count), Self.transient)
                    }
                    guard status == SQLITE_OK, sqlite3_bind_int64(query, 2, id) == SQLITE_OK,
                          sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
                }
            }
            // Resume from the last row so it can anchor the next batch.
            try Self.statement(db, "INSERT INTO metadata VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value") { query in
                try Self.bind(query, 1, key)
                try Self.bind(query, 2, String(last.sample.time.timeIntervalSince1970))
                guard sqlite3_step(query) == SQLITE_DONE else { throw Self.error(db) }
            }
        }
    }

    private static func decodeRows<T: Decodable>(_ query: OpaquePointer, as type: T.Type) throws -> [T] {
        let decoder = JSON.decoder()
        var rows: [T] = []
        while true {
            switch sqlite3_step(query) {
            case SQLITE_ROW: rows.append(try decoder.decode(type, from: EvidenceCodec.unpack(blob(query))))
            case SQLITE_DONE: return rows
            default: throw WritewakeError("Could not read history rows")
            }
        }
    }

    public enum BackupFormat { case original, compact, legacy }

    public func backup(to url: URL, format: BackupFormat = .original) throws {
        let parent = url.deletingLastPathComponent()
        guard let resolved = realpath(parent.path, nil) else { throw WritewakeError("Backup directory is unavailable") }
        defer { free(resolved) }
        let path = String(cString: resolved) + "/" + url.lastPathComponent
        var parentInfo = stat()
        guard stat(String(cString: resolved), &parentInfo) == 0,
              parentInfo.st_uid == geteuid(), parentInfo.st_mode & 0o022 == 0 else {
            throw WritewakeError("Choose a backup directory you own without group or public write access.")
        }
        try Self.requireUnusedSidecars(path)
        let scratch = String(cString: resolved) + "/.writewake-backup-" + UUID().uuidString
        guard mkdir(scratch, 0o700) == 0 else { throw WritewakeError("Cannot create private backup staging directory") }
        let temp = scratch + "/snapshot"
        defer {
            for suffix in ["", "-journal", "-wal", "-shm"] { unlink(temp + suffix) }
            rmdir(scratch)
        }
        let file = open(temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw WritewakeError("Cannot create backup file") }
        close(file)
        try copySnapshot(temp, format: format)
        // macOS may leave a scratch shm index after switching the copy to DELETE.
        // The snapshot is closed, verified and private. Never touch destination sidecars.
        if unlink(temp + "-shm") != 0 && errno != ENOENT { throw WritewakeError("Backup staging failed") }
        try Self.requireUnusedSidecars(temp)
        try Self.requireUnusedSidecars(path)
        guard renamex_np(temp, path, UInt32(RENAME_EXCL)) == 0 else {
            throw WritewakeError("Cannot publish backup. Choose a new destination file.")
        }
    }

    private func copySnapshot(_ temp: String, format: BackupFormat) throws {
        var destination: OpaquePointer?
        defer { if let destination { sqlite3_close(destination) } }
        guard sqlite3_open_v2(temp, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOFOLLOW, nil) == SQLITE_OK,
              let destination, let operation = sqlite3_backup_init(destination, "main", db, "main") else {
            throw WritewakeError("Could not start SQLite backup")
        }
        let result = sqlite3_backup_step(operation, -1)
        let closeResult = sqlite3_backup_finish(operation)
        guard result == SQLITE_DONE, closeResult == SQLITE_OK else { throw Self.error(destination) }
        try Self.execute(destination, "PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE;")
        if format != .original {
            try Self.statement(destination, "SELECT 1 FROM sqlite_master WHERE type='trigger'") { query in
                guard sqlite3_step(query) == SQLITE_DONE else { throw WritewakeError("Unexpected history triggers") }
            }
            try Self.execute(destination, "BEGIN IMMEDIATE;")
            for table in ["native_windows", "anomalies", "anomaly_followups"] {
                try Self.convertEvidence(destination, table: table, pack: format == .compact)
            }
            try Self.execute(destination, "PRAGMA user_version=\(format == .compact ? 6 : 5); COMMIT; PRAGMA page_size=1024; VACUUM;")
        }
        guard try Self.readIdentity(destination, key: "machine") == machine,
              try Self.readIdentity(destination, key: "salt") == salt,
              try !StorageMode.walHeader(destination) else { throw WritewakeError("Unexpected backup identity or journal") }
        try Self.statement(destination, "PRAGMA integrity_check") { query in
            guard sqlite3_step(query) == SQLITE_ROW, Self.string(query) == "ok" else {
                throw WritewakeError("Backup failed integrity check")
            }
        }
        try Self.statement(destination, "PRAGMA foreign_key_check") { query in
            guard sqlite3_step(query) == SQLITE_DONE else { throw WritewakeError("Broken history references") }
        }
    }

    // Walk one row at a time. Reset the cursor before mutating its table.
    private static func convertEvidence(_ db: OpaquePointer, table: String, pack: Bool) throws {
        try statement(db, "SELECT rowid,payload FROM \(table) WHERE rowid>=? ORDER BY rowid LIMIT 1") { read in
            try statement(db, "UPDATE \(table) SET payload=? WHERE rowid=?") { write in
                var next = Int64.min
                while true {
                    guard sqlite3_bind_int64(read, 1, next) == SQLITE_OK else { throw error(db) }
                    let result = sqlite3_step(read)
                    if result == SQLITE_DONE { break }
                    guard result == SQLITE_ROW else { throw error(db) }
                    let id = sqlite3_column_int64(read, 0)
                    let original = blob(read, index: 1)
                    sqlite3_reset(read)
                    let raw = try EvidenceCodec.unpack(original)
                    switch table {
                    case "native_windows": _ = try JSON.decoder().decode(NativeWindow.self, from: raw)
                    case "anomalies": _ = try JSON.decoder().decode(Anomaly.self, from: raw)
                    default: _ = try JSON.decoder().decode(NativeFrame.self, from: raw)
                    }
                    let bytes = pack ? try EvidenceCodec.pack(raw) : raw
                    if bytes != original {
                        guard try EvidenceCodec.unpack(bytes) == raw,
                              bytes.withUnsafeBytes({ sqlite3_bind_blob(write, 1, $0.baseAddress, Int32($0.count), transient) }) == SQLITE_OK,
                              sqlite3_bind_int64(write, 2, id) == SQLITE_OK,
                              sqlite3_step(write) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw error(db) }
                        sqlite3_reset(write)
                    }
                    if id == Int64.max { break }
                    next = id + 1
                }
            }
        }
    }

    public func integrity() throws -> Bool {
        try Self.statement(db, "PRAGMA quick_check") { query in
            sqlite3_step(query) == SQLITE_ROW && Self.string(query) == "ok"
        }
    }

    private static func identity(_ db: OpaquePointer, key: String) throws -> String {
        try statement(db, "INSERT OR IGNORE INTO metadata(key,value) VALUES(?,?)") { query in
            try bind(query, 1, key)
            try bind(query, 2, UUID().uuidString.lowercased())
            guard sqlite3_step(query) == SQLITE_DONE else { throw error(db) }
        }
        return try readIdentity(db, key: key)
    }

    private static func readIdentity(_ db: OpaquePointer, key: String) throws -> String {
        try statement(db, "SELECT value FROM metadata WHERE key=?") { query in
            try bind(query, 1, key)
            guard sqlite3_step(query) == SQLITE_ROW else {
                throw WritewakeError("Cannot read history identity. Check database integrity and your backup.")
            }
            return string(query)
        }
    }

    private static func checkPrivate(_ path: String, isDirectory: Bool, allowMissing: Bool = false) throws {
        var attributes = stat()
        if lstat(path, &attributes) != 0 && errno == ENOENT && allowMissing { return }
        let type = attributes.st_mode & S_IFMT
        guard type == (isDirectory ? S_IFDIR : S_IFREG), attributes.st_uid == geteuid(),
              attributes.st_mode & 0o077 == 0, isDirectory || attributes.st_nlink == 1 else {
            throw WritewakeError("The history folder must belong to you and be closed to other users. Use chmod 700 on the folder and chmod 600 on history.sqlite3")
        }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func bind(_ query: OpaquePointer, _ index: Int32, _ value: String) throws {
        guard !value.utf8.contains(0), sqlite3_bind_text(query, index, value, -1, transient) == SQLITE_OK else {
            throw WritewakeError("Invalid database key")
        }
    }

    private static func blob(_ query: OpaquePointer, index: Int32 = 0) -> Data {
        guard let pointer = sqlite3_column_blob(query, index) else { return Data() }
        return Data(bytes: pointer, count: Int(sqlite3_column_bytes(query, index)))
    }

    private static func string(_ query: OpaquePointer) -> String {
        guard let pointer = sqlite3_column_text(query, 0) else { return "" }
        return String(cString: pointer)
    }

    private static func statement<T>(_ db: OpaquePointer, _ sql: String,
                                     body: (OpaquePointer) throws -> T) throws -> T {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &query, nil) == SQLITE_OK, let query else { throw error(db) }
        defer { sqlite3_finalize(query) }
        return try body(query)
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error(db) }
    }

    private static func error(_ db: OpaquePointer) -> WritewakeError {
        WritewakeError("SQLite: " + String(cString: sqlite3_errmsg(db)))
    }
}
