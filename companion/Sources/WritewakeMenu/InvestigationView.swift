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
        SeaPage { header } content: {
                if result.timeline.filter({ $0.writtenBytes > 0 }).count > 1 { TimelineChart(result: result) }
                if !result.contributors.isEmpty || (result.swapBytes ?? 0) > 0 { who }
                if !result.findings.isEmpty { evidence }
                steps
                completeness
                if !result.similar.isEmpty { similar }
        }
        .textSelection(.enabled)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(readable.range(result.start, result.end)).foregroundStyle(Style.muted)
            Headline(text: result.headline, emphasis: result.writtenBytes.map(Readable.bytes))
            Text(result.summary).font(.title3).foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct Entry: Identifiable {
        var id: String { name }
        let name: String, bytes: UInt64, detail: String, note: String?, icon: SourceIcon?, tint: Color
    }

    private var entries: [Entry] {
        let palette = Palette(result)
        var rows = result.contributors.enumerated().filter { $0.offset < 3 || $0.element.writtenBytes >= (result.writtenBytes ?? 0) / 100 }.map { _, item in
            let label = palette.writerLabel(item.name)
            return Entry(name: label, bytes: item.writtenBytes,
                  detail: [item.share.map(Readable.percent), item.typicalDayBytes.map { "usually \(Readable.bytes($0)) a day" },
                           item.firstSeenHere ? "not seen before" : nil].compactMap { $0 }.joined(separator: ", "),
                  note: item.note, icon: SourceIcon(bundle: item.bundle, category: item.category, kind: item.kind), tint: palette.color(label))
        }
        if let swap = result.swapBytes, swap > 0 {
            rows.append(Entry(name: Palette.swapping, bytes: swap, detail: result.swapShare.map(Readable.percent) ?? "",
                              note: "Memory that macOS moved to the SSD to make room.", icon: SourceIcon(bundle: nil, category: .memory, kind: .kernel),
                              tint: Style.swap))
        }
        rows.sort { $0.bytes > $1.bytes }
        if let missing = result.unexplainedBytes, let total = result.writtenBytes, let share = Investigation.unmatchedShare(missing: missing, total: total) {
            rows.append(Entry(name: "Not matched to an app", bytes: missing, detail: Readable.percent(share), note: nil,
                              icon: SourceIcon(bundle: nil, category: .other, kind: .system), tint: Style.rest))
        }
        return rows
    }

    private var who: some View {
        LabeledSection(title: "Who") {
            let rows = entries, largest = rows.map(\.bytes).max() ?? 0
            ForEach(rows) { row in
                WriterRow(name: row.name, bytes: row.bytes, largest: largest, detail: row.detail, tint: row.tint, icon: row.icon)
                    .help(row.note ?? "")
            }
        }
    }

    private var evidence: some View {
        LabeledSection(title: "Evidence") {
            // The list above already says who and how much is unmatched.
            ForEach(result.findings.filter { $0.topic != .gap && $0.topic != .contributors }) { finding in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: symbol(finding.topic)).foregroundStyle(Style.muted).frame(width: 18).accessibilityHidden(true)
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
        LabeledSection(title: "What to do") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(result.nextSteps, id: \.self) { step in
                    Text(step).fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Style.teal)
        }
    }

    private var completeness: some View {
        LabeledSection(title: "Completeness") {
            if let explained = result.explainedBytes, let total = result.writtenBytes, total > 0 {
                let share = Double(explained) / Double(total)
                HStack(spacing: 10) {
                    ProgressView(value: share).frame(width: 120).accessibilityHidden(true)
                    Text("\(Readable.percent(share)) of the writes are matched to apps, services or swapping")
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if result.coverage.resolutionSeconds > 0 {
                    Text("Timing is accurate to about \(Readable.duration(result.coverage.resolutionSeconds)).")
                }
                ForEach(result.coverage.notes, id: \.self) { Text($0).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.callout).foregroundStyle(Style.muted)
        }
    }

    private var similar: some View {
        LabeledSection(title: result.eventID == nil ? "Busy periods inside" : "Earlier periods like it") {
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
    static let total = "SSD total"
    static let other = "Everything else"
    let leaders: [String]
    private let writers: Set<String>

    init(_ result: Investigation) {
        leaders = result.contributors.filter { $0.kind != .kernel }.prefix(2).map(\.name)
        writers = Set(result.contributors.map(\.name))
    }

    // Synthetic categories and real writers must have distinct labels in the legend.
    func writerLabel(_ name: String) -> String {
        guard [Self.total, Self.swapping, Self.other, "Not matched to an app"].contains(name) else { return name }
        var label = name + " (writer)"
        while writers.contains(label) { label += " (writer)" }
        return label
    }

    var labels: [String] { leaders.map(writerLabel) }

    func color(_ name: String) -> Color {
        if name == Self.total { return Style.muted }
        if name == Self.swapping { return Style.swap }
        switch labels.firstIndex(of: name) {
        case 0: return Style.first
        case 1: return Style.second
        default: return Style.rest
        }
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
        let bytes: UInt64
        let from: Double, to: Double
    }

    /// Short periods show speed, which makes stretches of different length comparable.
    /// Long ones show totals per block, because half-minute bursts are too thin to see.
    private let block: TimeInterval?
    private let palette: Palette
    private let points: [Investigation.Point]
    private let segments: [Segment]

    /// Ticks on round clock times in the local time zone.
    static func ticks(from start: Date, to end: Date, calendar: Calendar = .current) -> [Date] {
        let span = end.timeIntervalSince(start)
        let step = [60, 120, 300, 600, 900, 1800, 3600, 7200, 10800, 21600, 43200, 86400, 172800, 604800].first { span / $0 <= 6 } ?? 604800
        let origin = calendar.startOfDay(for: start)
        var tick = origin.addingTimeInterval((start.timeIntervalSince(origin) / step).rounded(.up) * step), found: [Date] = []
        while tick <= end { found.append(tick); tick += step }
        // A label centred on either edge would be cut off.
        return found.filter { $0.timeIntervalSince(start) > span * 0.06 && end.timeIntervalSince($0) > span * 0.06 }
    }

    var names: [String] {
        let visible = Set(segments.map(\.name))
        let ordered = palette.labels + [Palette.swapping, Palette.other, Palette.total]
        return ordered.filter(visible.contains)
    }

    static func parts(_ point: Investigation.Point, leaders: [String]) -> [(String, UInt64)] {
        if point.exceedsSSD { return [(Palette.total, point.writtenBytes)] }
        var parts = leaders.map { name in (name, point.sources.first { $0.name == name }?.writtenBytes ?? 0) }
        parts.append((Palette.swapping, point.swapBytes))
        let named = parts.reduce(0) { $0 + $1.1 }
        parts.append((Palette.other, point.writtenBytes > named ? point.writtenBytes - named : 0))
        return parts
    }

    init(result: Investigation) {
        self.result = result
        let span = result.end.timeIntervalSince(result.start)
        let block: TimeInterval? = span <= 3 * 3600 ? nil : [900, 1800, 3600, 10800, 21600, 86400].first { span / $0 <= 60 } ?? 86400
        self.block = block
        let palette = Palette(result)
        self.palette = palette
        points = block.map { result.blocks(of: $0) } ?? result.timeline
        segments = points.flatMap { point -> [Segment] in
            let parts = Self.parts(point, leaders: palette.leaders)
            let divisor = block == nil ? 1e6 * max(1, point.end.timeIntervalSince(point.start)) : 1e9
            let writerCount = point.exceedsSSD ? 0 : palette.leaders.count
            var base = 0.0
            return parts.enumerated().compactMap { index, part in
                let (raw, bytes) = part
                guard bytes > 0 else { return nil }
                let name = index < writerCount ? palette.writerLabel(raw) : raw
                let from = base
                base += Double(bytes) / divisor
                return Segment(id: "\(point.start.timeIntervalSince1970)\(name)", point: point, name: name, bytes: bytes, from: from, to: base)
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
        let gaps = gaps
        LabeledSection(title: "When") {
            Text(caption).font(.callout).foregroundStyle(Style.muted).monospacedDigit().lineLimit(1)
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
                    .accessibilityValue(Readable.bytes(segment.bytes))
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
            .padding(.top, 8)
            HStack(spacing: 14) {
                ForEach(names, id: \.self) { name in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(palette.color(name)).frame(width: 9, height: 9)
                        Text(name == Palette.other && (result.unexplainedBytes ?? 0) > (result.writtenBytes ?? 0) / 10 ? "Others and unmatched" : name)
                    }
                }
            }
            .font(.caption).foregroundStyle(Style.muted).accessibilityHidden(true)
            if points.contains(where: \.exceedsSSD) {
                Text("Where app totals exceed SSD writes, the bar shows the SSD total without a breakdown.").font(.caption).foregroundStyle(Style.muted)
            }
            if !gaps.isEmpty {
                Text("Shaded: asleep or recorded without detail. Any writes then still count in the total.").font(.caption).foregroundStyle(Style.muted)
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
        if point.exceedsSSD { names = ["SSD breakdown unavailable"] }
        let time = point.end.timeIntervalSince(point.start) > 90 ? readable.range(point.start, point.end) : point.start.formatted(date: .omitted, time: .standard)
        return "\(time)  \(Readable.bytes(point.writtenBytes))" + (names.isEmpty ? "" : "  " + names.joined(separator: ", "))
    }
}
