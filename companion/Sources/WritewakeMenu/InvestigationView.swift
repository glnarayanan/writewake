import Charts
import SwiftUI
import WritewakeCore

/// One period: the answer first, then when, who, what the evidence shows and what to do.
struct InvestigationView: View {
    let store: Store
    let navigator: Navigator
    let period: Period
    @State private var result: Result<Investigation, WritewakeError>?

    var body: some View {
        Group {
            switch result {
            case nil: ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failure(let error):
                ContentUnavailableView("Nothing to show", systemImage: "clock.badge.questionmark", description: Text(error.detail))
            case .success(let result): InvestigationPage(result: result, navigator: navigator)
            }
        }
        .task(id: TaskKey(period: period, refreshed: store.refreshed)) {
            let answer = await store.investigate(period)
            // A slower answer for another period must not replace this one.
            if !Task.isCancelled { result = answer }
        }
        .onChange(of: period) { result = nil }
    }

    private struct TaskKey: Equatable { let period: Period; let refreshed: Date? }
}

struct InvestigationPage: View {
    let result: Investigation
    let navigator: Navigator
    private let readable = Readable(locale: .current)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if result.timeline.filter({ $0.writtenBytes > 0 }).count > 1 { TimelineChart(result: result) }
                if !result.contributors.isEmpty || (result.swapBytes ?? 0) > 0 { who }
                if !result.findings.isEmpty { evidence }
                steps
                completeness
                if !result.similar.isEmpty { similar }
            }
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .textSelection(.enabled)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(readable.range(result.start, result.end)).foregroundStyle(.secondary)
            Text(result.headline).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(result.summary).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct Entry: Identifiable {
        var id: String { name }
        let name: String, bytes: UInt64, detail: String, note: String?, icon: SourceIcon?, tint: Color
    }

    private var entries: [Entry] {
        let palette = Palette(result)
        var rows = result.contributors.enumerated().filter { $0.offset < 3 || $0.element.writtenBytes >= (result.writtenBytes ?? 0) / 100 }.map { _, item in
            Entry(name: item.name, bytes: item.writtenBytes,
                  detail: [item.share.map(Readable.percent), item.typicalDayBytes.map { "usually \(Readable.bytes($0)) a day" },
                           item.firstSeenHere ? "not seen before" : nil].compactMap { $0 }.joined(separator: ", "),
                  note: item.note, icon: SourceIcon(bundle: item.bundle, category: item.category, kind: item.kind), tint: palette.color(item.name))
        }
        if let swap = result.swapBytes, swap > 0 {
            rows.append(Entry(name: Palette.swapping, bytes: swap, detail: result.swapShare.map(Readable.percent) ?? "",
                              note: "Memory that macOS moved to the SSD to make room.", icon: SourceIcon(bundle: nil, category: .memory, kind: .kernel),
                              tint: Style.swap))
        }
        rows.sort { $0.bytes > $1.bytes }
        if let missing = result.unexplainedBytes, let total = result.writtenBytes, Double(missing) >= 0.02 * Double(total) {
            rows.append(Entry(name: "Not matched to an app", bytes: missing, detail: Readable.percent(Double(missing) / Double(total)), note: nil,
                              icon: SourceIcon(bundle: nil, category: .other, kind: .system), tint: Style.rest))
        }
        return rows
    }

    private var who: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Who").font(.headline).accessibilityAddTraits(.isHeader)
            let rows = entries, largest = rows.map(\.bytes).max() ?? 0
            ForEach(rows) { row in
                WriterRow(name: row.name, bytes: row.bytes, largest: largest, detail: row.detail, tint: row.tint, icon: row.icon)
                    .help(row.note ?? "")
            }
        }
    }

    private var evidence: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What the evidence shows").font(.headline).accessibilityAddTraits(.isHeader)
            // The list above already says who and how much is unmatched.
            ForEach(result.findings.filter { $0.topic != .gap && $0.topic != .contributors }) { finding in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol(finding.topic)).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
                    Text(finding.text + (finding.basis == "inferred" ? " Likely, not proven." : "")).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func symbol(_ topic: Investigation.Finding.Topic) -> String {
        switch topic {
        case .size: "chart.bar"
        case .contributors, .newApp: "app.badge"
        case .memory: "memorychip"
        case .wake: "sunrise"
        case .restart: "power"
        case .updates: "arrow.down.circle"
        case .sync: "arrow.triangle.2.circlepath"
        case .indexing: "magnifyingglass"
        case .pattern: "calendar"
        case .gap: "questionmark.circle"
        case .wear: "internaldrive"
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("What to do").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(result.nextSteps, id: \.self) { step in
                Text(step).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.faint, in: RoundedRectangle(cornerRadius: 12))
    }

    private var completeness: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How complete this is").font(.headline).accessibilityAddTraits(.isHeader)
            if let explained = result.explainedBytes, let total = result.writtenBytes, total > 0 {
                let share = Double(explained) / Double(total)
                HStack(spacing: 10) {
                    ProgressView(value: share).frame(width: 120).tint(.primary).accessibilityHidden(true)
                    Text("\(Readable.percent(share)) of the writes are matched to apps, services or swapping")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if result.coverage.resolutionSeconds > 0 {
                    Text("Timing is accurate to about \(Readable.duration(result.coverage.resolutionSeconds)).")
                }
                ForEach(result.coverage.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var similar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(result.eventID == nil ? "Busy periods inside" : "Earlier periods like it").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(result.similar.prefix(5)) { event in
                EventButton(event: event) { navigator.place = .period(.event(event.id)) }.padding(.horizontal, 8)
            }
        }
    }
}

/// Colour follows the source across the chart and the list. Only the two leaders and swapping
/// get one, which keeps them distinct for colour-blind readers.
struct Palette {
    static let swapping = "Memory swapping"
    static let other = "Everything else"
    let leaders: [String]

    init(_ result: Investigation) {
        leaders = result.contributors.filter { $0.kind != .kernel }.prefix(2).map(\.name)
    }

    func color(_ name: String) -> Color {
        name == Self.swapping ? Style.swap : name == leaders.first ? Style.first : name == leaders.dropFirst().first ? Style.second : Style.rest
    }
}

struct TimelineChart: View {
    let result: Investigation
    @State private var hovered: Investigation.Point?
    private let readable = Readable(locale: .current)

    private struct Segment: Identifiable {
        let id: String
        let point: Investigation.Point
        let name: String
        let from: Double, to: Double
    }

    /// Short periods show speed, which makes stretches of different length comparable.
    /// Long ones show totals per block, because half-minute bursts are too thin to see.
    private var block: TimeInterval? {
        let span = result.end.timeIntervalSince(result.start)
        return span <= 3 * 3600 ? nil : [900, 1800, 3600, 10800, 21600, 86400].first { span / $0 <= 60 } ?? 86400
    }

    private func height(_ bytes: UInt64, _ point: Investigation.Point) -> Double {
        block == nil ? Double(bytes) / 1e6 / max(1, point.end.timeIntervalSince(point.start)) : Double(bytes) / 1e9
    }

    private var points: [Investigation.Point] {
        guard let block else { return result.timeline }
        return result.blocks(of: block)
    }

    /// Ticks on round clock times in the local time zone.
    static func ticks(from start: Date, to end: Date, calendar: Calendar = .current) -> [Date] {
        let span = end.timeIntervalSince(start)
        let step = [60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800].first { span / $0 <= 6 } ?? 604800
        let origin = calendar.startOfDay(for: start)
        var tick = origin.addingTimeInterval((start.timeIntervalSince(origin) / step).rounded(.up) * step), found: [Date] = []
        while tick <= end { found.append(tick); tick += step }
        // A label centred on either edge would be cut off.
        return found.filter { $0.timeIntervalSince(start) > span * 0.04 && end.timeIntervalSince($0) > span * 0.04 }
    }

    private var names: [String] {
        let palette = Palette(result)
        return palette.leaders + ((result.swapBytes ?? 0) > 0 ? [Palette.swapping] : []) + [Palette.other]
    }

    private var segments: [Segment] {
        let palette = Palette(result)
        return points.flatMap { point -> [Segment] in
            var parts = palette.leaders.map { name in (name, point.sources.first { $0.name == name }?.writtenBytes ?? 0) }
            parts.append((Palette.swapping, point.swapBytes))
            let named = parts.reduce(0) { $0 + $1.1 }
            parts.append((Palette.other, point.writtenBytes > named ? point.writtenBytes - named : 0))
            var base = 0.0
            return parts.compactMap { name, bytes in
                guard bytes > 0 else { return nil }
                defer { base += height(bytes, point) }
                return Segment(id: "\(point.start.timeIntervalSince1970)\(name)", point: point, name: name, from: base, to: base + height(bytes, point))
            }
        }
    }

    /// Stretches without detail. An empty chart there would look like an idle SSD.
    private var gaps: [Investigation.Point] {
        guard block == nil else { return [] }
        var found: [(Date, Date)] = [], last = result.start
        for point in result.timeline {
            if point.start.timeIntervalSince(last) > 45 { found.append((last, point.start)) }
            last = max(last, point.end)
        }
        if result.end.timeIntervalSince(last) > 45 { found.append((last, result.end)) }
        return found.map { Investigation.Point(start: $0.0, end: $0.1) }
    }

    var body: some View {
        let palette = Palette(result), gaps = gaps
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("When").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(caption).font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Chart {
                ForEach(gaps) { gap in
                    RectangleMark(xStart: .value("From", gap.start), xEnd: .value("To", gap.end))
                        .foregroundStyle(Color.primary.opacity(0.05))
                        .accessibilityLabel("\(readable.range(gap.start, gap.end)), no detail")
                }
                ForEach(segments) { segment in
                    RectangleMark(xStart: .value("From", segment.point.start), xEnd: .value("To", segment.point.end),
                                  yStart: .value("Written", segment.from), yEnd: .value("Written", segment.to))
                    .foregroundStyle(palette.color(segment.name))
                    .opacity(hovered == nil || hovered?.start == segment.point.start ? 1 : 0.45)
                    .accessibilityLabel("\(readable.time(segment.point.start)), \(segment.name)")
                    .accessibilityValue(Readable.bytes(UInt64((segment.to - segment.from) * (block == nil ? 1e6 * segment.point.end.timeIntervalSince(segment.point.start) : 1e9))))
                }
            }
            .chartXScale(domain: result.start...max(result.end, result.start.addingTimeInterval(60)))
            .chartPlotStyle { $0.clipped() }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel { if let number = value.as(Double.self) { Text("\(number.formatted()) \(block == nil ? "MB/s" : "GB")") } }
                }
            }
            .chartXAxis {
                AxisMarks(values: Self.ticks(from: result.start, to: result.end)) { _ in
                    AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel(format: long ? .dateTime.weekday().hour() : .dateTime.hour().minute(), anchor: .top)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { box in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let location) = phase, let frame = proxy.plotFrame,
                                  let date: Date = proxy.value(atX: location.x - box[frame].minX) else { hovered = nil; return }
                            hovered = points.first { $0.start <= date && date < $0.end }
                        }
                }
            }
            .frame(height: 170)
            HStack(spacing: 14) {
                ForEach(names, id: \.self) { name in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(palette.color(name)).frame(width: 9, height: 9)
                        Text(name == Palette.other && (result.unexplainedBytes ?? 0) > (result.writtenBytes ?? 0) / 10 ? "Others and unmatched" : name)
                    }
                }
            }
            .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            if !gaps.isEmpty {
                Text("Shaded: asleep or recorded without detail. Any writes then still count in the total.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var long: Bool { result.end.timeIntervalSince(result.start) > 30 * 3600 }

    private var caption: String {
        guard let point = hovered else {
            if let block { return "Each bar is \(Readable.duration(block))" }
            return result.peakTime.map { "Fastest at " + readable.time($0) } ?? ""
        }
        var names = point.sources.prefix(2).map { "\($0.name) \(Readable.bytes($0.writtenBytes))" }
        if point.swapBytes > 0 { names.append("swapping \(Readable.bytes(point.swapBytes))") }
        let time = point.end.timeIntervalSince(point.start) > 90 ? readable.range(point.start, point.end) : point.start.formatted(date: .omitted, time: .standard)
        return "\(time)  \(Readable.bytes(point.writtenBytes))" + (names.isEmpty ? "" : "  " + names.joined(separator: ", "))
    }
}
