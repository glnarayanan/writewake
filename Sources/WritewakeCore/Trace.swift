import Foundation

public struct TraceKey: Codable, Hashable {
    public let operation: String
    public let process: String?
    public let device: String?
    public let category: String
    public let second: String?
}

public struct TraceGroup: Codable {
    public let key: TraceKey
    public var events: Int
    public var bytes: UInt64
    public var missingBytes: Int
}

public struct TraceSummary: Codable {
    public var groups: [TraceGroup]
    public var lines: Int
    public var unsupported: Int
    public var malformed: Int
    public var excluded: Int
    public var overflowEvents: Int
    public var overflowBytes: UInt64
    public var bytesByOperation: [String: UInt64]? = nil
    public var bytesByCategory: [String: UInt64]? = nil
    public var unknownDeviceEvents: Int? = nil
    public var unknownDeviceBytes: UInt64? = nil
    public var missingByteEvents: Int? = nil
    public var eventsByOperation: [String: Int]? = nil

    public var supportedLines: Int { max(0, lines - unsupported - malformed) }
    public var relevantLines: Int { max(0, supportedLines - excluded) }
}

public struct TraceAggregator {
    private let devices: Set<String>
    private let maximumGroups: Int
    private let redactProcess: Bool
    private var groups: [TraceKey: TraceGroup] = [:]
    private var lines = 0
    private var unsupported = 0
    private var malformed = 0
    private var excluded = 0
    private var overflowEvents = 0
    private var overflowBytes: UInt64 = 0
    private var operationTotals: [String: UInt64] = [:]
    private var categoryTotals: [String: UInt64] = [:]
    private var unknownDeviceEvents = 0
    private var unknownDeviceBytes: UInt64 = 0
    private var missingByteEvents = 0
    private var operationEvents: [String: Int] = [:]

    public init(devices: Set<String>, maximumGroups: Int = 2048, redactProcess: Bool = false) {
        self.devices = devices
        self.redactProcess = redactProcess
        self.maximumGroups = max(1, min(maximumGroups, 8192))
    }

    public mutating func omitOversizedLine() {
        lines += 1
        malformed += 1
    }

    public mutating func ingest(_ line: String) {
        lines += 1
        let bytesOfLine = Array(line.utf8)
        var fields = TraceFields(bytesOfLine)
        guard bytesOfLine.count <= 16_384, let second = fields.timestamp() else {
            malformed += 1
            return
        }
        guard let operation = fields.operation() else { unsupported += 1; return }
        let bytes = fields.diskByteCount()
        let selector = fields.device()
        let device = selector.flatMap(TraceFields.diskName)
        if let selector, device == nil, !["NOTFOUND", "UNKNOWN", "CS"].contains(selector) {
            excluded += 1
            return
        }
        if let device, !devices.contains(device) { excluded += 1; return }
        let (path, process) = fields.pathAndProcess(redacted: redactProcess)
        operationEvents[operation, default: 0] += 1
        let category: String
        if path.hasPrefix("/private/var/vm/swapfile") || path.hasPrefix("/var/vm/swapfile") {
            category = "swapfile"
        } else if path.hasSuffix("-wal") || path.hasSuffix("-journal") {
            category = "database-journal"
        } else if path.hasSuffix(".sqlite") || path.hasSuffix(".sqlite3") || path.hasSuffix(".db") {
            category = "database"
        } else if path.contains("/Caches/") {
            category = "cache"
        } else {
            category = path.isEmpty ? "path-unavailable"
                : (path.hasPrefix("...") || path.hasPrefix("…") ? "path-truncated" : "unclassified")
        }
        if device == nil {
            unknownDeviceEvents += 1
            if let bytes { unknownDeviceBytes = Self.saturatingAdd(unknownDeviceBytes, bytes) }
        }
        if let bytes {
            operationTotals[operation] = Self.saturatingAdd(operationTotals[operation, default: 0], bytes)
            categoryTotals[category] = Self.saturatingAdd(categoryTotals[category, default: 0], bytes)
        } else { missingByteEvents += 1 }
        let key = TraceKey(operation: operation, process: process, device: device, category: category,
                           second: second)
        if var group = groups[key] {
            group.events += 1
            if let bytes { group.bytes = Self.saturatingAdd(group.bytes, bytes) }
            else { group.missingBytes += 1 }
            groups[key] = group
        } else if groups.count < maximumGroups {
            groups[key] = TraceGroup(key: key, events: 1, bytes: bytes ?? 0, missingBytes: bytes == nil ? 1 : 0)
        } else {
            overflowEvents += 1
            if let bytes { overflowBytes = Self.saturatingAdd(overflowBytes, bytes) }
        }
    }

    public var summary: TraceSummary {
        TraceSummary(groups: groups.values.sorted {
            if $0.bytes != $1.bytes { return $0.bytes > $1.bytes }
            func sortKey(_ row: TraceGroup) -> [String] {
                [row.key.operation, row.key.process ?? "", row.key.device ?? "", row.key.category, row.key.second ?? ""]
            }
            return sortKey($0).lexicographicallyPrecedes(sortKey($1))
        }, lines: lines, unsupported: unsupported, malformed: malformed, excluded: excluded,
           overflowEvents: overflowEvents, overflowBytes: overflowBytes, bytesByOperation: operationTotals,
           bytesByCategory: categoryTotals, unknownDeviceEvents: unknownDeviceEvents,
           unknownDeviceBytes: unknownDeviceBytes, missingByteEvents: missingByteEvents, eventsByOperation: operationEvents)
    }

    private static func saturatingAdd(_ first: UInt64, _ second: UInt64) -> UInt64 {
        let result = first.addingReportingOverflow(second)
        return result.overflow ? UInt64.max : result.partialValue
    }
}

// fs_usage metadata columns are ASCII. Decode only fields that are retained or classified.
private struct TraceFields {
    let line: [UInt8]
    var index = 0
    var end: Int

    init(_ line: [UInt8]) {
        self.line = line
        end = line.count
        while end > 0, Self.space(line[end - 1]) { end -= 1 }
    }

    static func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 13 }
    static func digit(_ byte: UInt8) -> Bool { (48...57).contains(byte) }

    mutating func skipSpace() {
        while index < end, Self.space(line[index]) { index += 1 }
    }

    mutating func token() -> ArraySlice<UInt8> {
        skipSpace()
        let start = index
        while index < end, !Self.space(line[index]) { index += 1 }
        return line[start..<index]
    }

    mutating func timestamp() -> String? {
        let value = token()
        let start = value.startIndex
        guard value.count >= 8, line[start + 2] == 58, line[start + 5] == 58,
              [0, 1, 3, 4, 6, 7].allSatisfy({ Self.digit(line[start + $0]) }) else { return nil }
        if value.count > 8 {
            guard value.count > 9, line[start + 8] == 46, value.dropFirst(9).allSatisfy(Self.digit) else { return nil }
        }
        return String(decoding: value.prefix(8), as: UTF8.self)
    }

    mutating func operation() -> String? {
        let value = token()
        let bracket = value.firstIndex(of: 91)
        let name = String(decoding: value[..<(bracket ?? value.endIndex)], as: UTF8.self)
        switch name {
        case "WrData", "WrMeta", "PgOut", "RdData", "RdMeta", "PgIn":
            if let bracket, !Self.flags(value[bracket...]) { return nil }
        case "RdChunkCS", "WrChunkCS", "RdMetaCS", "WrMetaCS", "RdBgTfCS", "WrBgTfCS", "RdBgMigrCS", "WrBgMigrCS":
            if bracket != nil { return nil }
        default: return nil
        }
        return name
    }

    static func flags(_ value: ArraySlice<UInt8>) -> Bool {
        guard value.count >= 3, value.last == 93 else { return false }
        var rest = value.dropFirst().dropLast()
        guard rest.first == 65 || rest.first == 83 else { return false }
        rest = rest.dropFirst()
        if rest.first == 78 { rest = rest.dropFirst() }
        if rest.first == 84 {
            rest = rest.dropFirst()
            if let first = rest.first, (49...57).contains(first) { rest = rest.dropFirst() }
            if rest.first == 85 { rest = rest.dropFirst() }
        }
        if rest.first == 80 { rest = rest.dropFirst() }
        return rest.isEmpty
    }

    mutating func diskByteCount() -> UInt64? {
        skipSpace()
        if line[index..<end].starts(with: [68, 61, 48, 120]) { _ = token() }
        skipSpace()
        guard line[index..<end].starts(with: [66, 61, 48, 120]) else { return nil }
        return UInt64(String(decoding: token().dropFirst(4), as: UTF8.self), radix: 16)
    }

    mutating func device() -> String? {
        skipSpace()
        if line[index..<end].starts(with: [66, 67, 58]) { _ = token(); skipSpace() }
        if index < end, line[index] == 91 {
            var cursor = index + 1
            while cursor < end, Self.space(line[cursor]) { cursor += 1 }
            let firstDigit = cursor
            while cursor < end, Self.digit(line[cursor]) { cursor += 1 }
            if cursor > firstDigit, cursor < end, line[cursor] == 93 { index = cursor + 1; skipSpace() }
        }
        guard line[index..<end].starts(with: [47, 100, 101, 118, 47]) else { return nil }
        return String(decoding: token().dropFirst(5), as: UTF8.self)
    }

    static func diskName(_ selector: String) -> String? {
        let name = selector.hasPrefix("rdisk") ? selector.dropFirst() : selector[...]
        guard name.hasPrefix("disk") else { return nil }
        let components = name.dropFirst(4).utf8.split(separator: 115, omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(digit) }) else { return nil }
        return String(name)
    }

    mutating func pathAndProcess(redacted: Bool) -> (String, String?) {
        skipSpace()
        let pathStart = index
        while index < end {
            let start = index
            let field = token()
            let separatorWidth = field.startIndex - start
            if start == pathStart || separatorWidth >= 2 {
                let whole = field.prefix(while: Self.digit)
                let rest = field.dropFirst(whole.count)
                if !whole.isEmpty, rest.first == 46, rest.count > 1, rest.dropFirst().allSatisfy(Self.digit) {
                    skipSpace()
                    if index + 1 < end, line[index] == 87, Self.space(line[index + 1]) {
                        index += 1
                        skipSpace()
                    }
                    let path = String(decoding: line[pathStart..<start], as: UTF8.self).trimmingCharacters(in: .whitespaces)
                    let process = redacted || index == end ? nil : String(decoding: line[index..<min(end, index + 256)], as: UTF8.self)
                    return (path, process)
                }
            }
        }
        return (String(decoding: line[pathStart..<end], as: UTF8.self), nil)
    }
}

struct TraceStream {
    var parser: TraceAggregator
    private var line: [UInt8] = []
    private var oversized = false

    init(devices: Set<String>, redactProcess: Bool) {
        parser = TraceAggregator(devices: devices, redactProcess: redactProcess)
    }

    mutating func consume(_ bytes: ArraySlice<UInt8>) {
        for byte in bytes {
            if byte == 10 { finishLine() }
            else if line.count < 16_384 { line.append(byte) }
            else { oversized = true }
        }
    }

    mutating func finish() -> TraceSummary {
        if !line.isEmpty || oversized { finishLine() }
        return parser.summary
    }

    private mutating func finishLine() {
        if oversized { parser.omitOversizedLine() }
        else { parser.ingest(String(decoding: line, as: UTF8.self)) }
        oversized = false
        line.removeAll(keepingCapacity: true)
    }
}
