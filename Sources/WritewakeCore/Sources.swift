import CProcess
import Darwin
import Foundation

/// What a write source is, so readers can tell an app from macOS itself.
public enum SourceKind: String, Codable, Hashable, Sendable {
    case app, tool, system, kernel
    case otherUser = "other-user"
}

/// Bytes written by one app, tool or service together with the helpers it launched.
public struct ActivitySource: Codable, Equatable {
    public var name: String
    public var kind: SourceKind
    public var bundle: String?
    public var writtenBytes: UInt64

    public init(name: String, kind: SourceKind, bundle: String? = nil, writtenBytes: UInt64) {
        self.name = name
        self.kind = kind
        self.bundle = bundle
        self.writtenBytes = writtenBytes
    }

    struct Key: Hashable { let name: String; let kind: SourceKind }
    var key: Key { Key(name: name, kind: kind) }

    static func merged(_ rows: [ActivitySource]) -> [ActivitySource] {
        var totals: [Key: ActivitySource] = [:]
        for row in rows {
            if totals[row.key] == nil { totals[row.key] = row }
            else {
                totals[row.key]?.writtenBytes += row.writtenBytes
                if totals[row.key]?.bundle == nil { totals[row.key]?.bundle = row.bundle }
            }
        }
        return totals.values.sorted {
            $0.writtenBytes != $1.writtenBytes ? $0.writtenBytes > $1.writtenBytes
                : ($0.name, $0.kind.rawValue) < ($1.name, $1.kind.rawValue)
        }
    }
}

/// Reads macOS's per-coalition write totals. They cover background services and helpers that
/// already exited, which per-process counters miss. Unavailable systems return nil.
final class SourceSampler {
    static let retained = 16
    private struct Label { let name: String; let kind: SourceKind; let bundle: String? }
    private var previous: [UInt64: UInt64]?
    private var highest: UInt64 = 0
    private var labels: [UInt64: Label] = [:]

    /// Identifiers only ever increase, so one above the last highest started inside this
    /// interval and all of its writes belong to it. Any other newcomer is only a baseline.
    static func deltas(previous: [UInt64: UInt64], highest: UInt64, current: [UInt64: UInt64]) -> [UInt64: UInt64] {
        var result: [UInt64: UInt64] = [:]
        for (id, bytes) in current {
            if let before = previous[id] {
                if bytes > before { result[id] = bytes - before }
            } else if id > highest, bytes > 0 { result[id] = bytes }
        }
        return result
    }

    func sample(pids: Set<Int32>) -> (sources: [ActivitySource], total: UInt64)? {
        var members: [UInt64: [Int32]] = [:]
        for pid in pids {
            var id: UInt64 = 0
            if writewake_coalition_for_pid(pid, &id) == 0 { members[id, default: []].append(pid) }
        }
        var current: [UInt64: UInt64] = [:]
        for id in members.keys {
            var bytes: UInt64 = 0
            if writewake_coalition_written(id, &bytes) == 0 { current[id] = bytes }
        }
        // A service that just quit keeps its total for a while. Read it once more for the last bytes.
        for id in (previous ?? [:]).keys where members[id] == nil {
            var bytes: UInt64 = 0
            if writewake_coalition_written(id, &bytes) == 0 { current[id] = bytes }
        }
        guard !current.isEmpty else { previous = nil; return nil }
        // Remember names while the processes still run. App bundles take longer to read, so they wait until needed.
        for (id, pids) in members where labels[id] == nil && current[id] != nil { labels[id] = Self.label(pids, quick: true) }
        defer {
            previous = current
            highest = max(highest, current.keys.max() ?? 0)
            labels = labels.filter { current[$0.key] != nil }
        }
        guard let previous else { return nil }
        let deltas = Self.deltas(previous: previous, highest: highest, current: current)
        var rows: [ActivitySource] = []
        // Resolve names only for sources worth keeping.
        for (id, bytes) in deltas.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }).prefix(48) {
            let label = labels[id] ?? Self.label(members[id] ?? [])
            labels[id] = label
            rows.append(ActivitySource(name: label.name, kind: label.kind, bundle: label.bundle, writtenBytes: bytes))
        }
        return (Array(ActivitySource.merged(rows).prefix(Self.retained)), deltas.values.reduce(0, +))
    }

    private static func label(_ pids: [Int32]) -> Label { label(pids, quick: false)! }

    private static func label(_ pids: [Int32], quick: Bool) -> Label? {
        let pids = pids.sorted()
        if pids.first == 1 { return Label(name: "macOS kernel", kind: .kernel, bundle: nil) }
        var fallback: Label?
        for pid in pids {
            var uid: uid_t = 0
            guard writewake_process_owner(pid, &uid) == 0 else { continue }
            // Service accounts sit below 500. Never name another person's processes.
            guard uid == getuid() || uid < 500 else { return Label(name: "Other user accounts", kind: .otherUser, bundle: nil) }
            var buffer = [CChar](repeating: 0, count: 4096)
            guard writewake_process_path(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            let own = uid == getuid()
            if let app = NativeSampler.applicationBundle(in: path) {
                if quick { return nil }
                let system = !own || path.hasPrefix("/System/") || path.hasPrefix("/usr/")
                return Label(name: app.name, kind: system ? .system : .app, bundle: Bundle(url: app.url)?.bundleIdentifier)
            }
            if fallback == nil {
                let system = !own || ["/System/", "/usr/libexec/", "/usr/sbin/"].contains { path.hasPrefix($0) }
                fallback = Label(name: serviceName(path), kind: system ? .system : .tool, bundle: nil)
            }
        }
        return fallback ?? Label(name: "Unidentified process", kind: .tool, bundle: nil)
    }

    /// Some tools install each version as a file named after it. Use the folder that names the tool.
    static func serviceName(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init)
        guard let last = parts.last else { return "Unidentified process" }
        guard last.wholeMatch(of: /v?[0-9]+(\.[0-9]+)*/) != nil else { return last }
        return parts.dropLast().last { !["versions", "bin", "current"].contains($0.lowercased()) } ?? last
    }
}

/// A compact timeline stored with each batch of native samples. Sizes per point are rounded to
/// kilobytes; the totals are exact.
public struct WindowActivity: Codable {
    public struct Source: Codable {
        public let name: String
        public let kind: SourceKind
        public let bundle: String?
        public let writtenBytes: UInt64
        /// Kilobytes per point, aligned with `ends`.
        public let series: [UInt64]
    }

    /// End of each point, in seconds after the window start.
    public let ends: [Double]
    /// Awake seconds inside each point.
    public let awake: [Double]
    /// SSD kilobytes per point. Nil where the counter was unavailable.
    public let ssd: [UInt64?]
    /// Swap-out kilobytes per point.
    public let swap: [UInt64?]
    public let ssdBytes: UInt64
    public let swapBytes: UInt64
    /// Everything macOS attributed to a source, on any disk. Nil when unavailable.
    public let attributedBytes: UInt64?
    /// Only mixed batches need per-point exceptions to the aggregate availability.
    let missingAttribution: [Int]?
    public let sources: [Source]

    public init?(_ frames: [NativeFrame], start: Date) {
        guard frames.contains(where: { $0.awakeSeconds != nil }) else { return nil }
        ends = frames.map { ($0.time.timeIntervalSince(start) * 10).rounded() / 10 }
        awake = frames.map { (($0.awakeSeconds ?? 0) * 10).rounded() / 10 }
        let written = frames.map { frame -> UInt64? in
            let values = frame.block.compactMap(\.bytesWritten)
            return values.isEmpty ? nil : values.reduce(0, +)
        }
        let page = UInt64(getpagesize())
        ssd = written.map { $0.map { $0 / 1000 } }
        swap = frames.map { $0.swapOutPages.map { $0 * page / 1000 } }
        ssdBytes = written.compactMap { $0 }.reduce(0, +)
        swapBytes = frames.compactMap(\.swapOutPages).reduce(0, +) * page
        let attributed = frames.compactMap(\.attributedWriteBytes)
        attributedBytes = attributed.isEmpty ? nil : attributed.reduce(0, +)
        missingAttribution = attributed.isEmpty || attributed.count == frames.count ? nil
            : frames.indices.filter { frames[$0].attributedWriteBytes == nil }
        sources = ActivitySource.merged(frames.flatMap { $0.sources ?? [] }).prefix(12).map { total in
            Source(name: total.name, kind: total.kind, bundle: total.bundle, writtenBytes: total.writtenBytes,
                   series: frames.map { frame in
                       (frame.sources?.first { $0.key == total.key }?.writtenBytes ?? 0) / 1000
                   })
        }
    }
}
