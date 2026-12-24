import Charts
import SwiftUI
import WritewakeCore

struct DayBytes: Sendable, Identifiable {
    var id: Date { day }
    let day: Date
    let bytes: UInt64

    /// Every calendar day in order, so quiet and unmonitored days keep their place.
    static func recent(_ known: [DayBytes], count: Int, until: Date, calendar: Calendar = .current) -> [DayBytes] {
        let last = calendar.startOfDay(for: until)
        return (0..<max(1, count)).reversed().compactMap { back in
            calendar.date(byAdding: .day, value: -back, to: last).map { day in
                known.first { $0.day == day } ?? DayBytes(day: day, bytes: 0)
            }
        }
    }

    /// From the first day with data to the last, at least a week and at most a month.
    static func span(_ known: [DayBytes], until: Date, calendar: Calendar = .current) -> [DayBytes] {
        let first = known.map(\.day).min() ?? until
        let days = (calendar.dateComponents([.day], from: calendar.startOfDay(for: first), to: calendar.startOfDay(for: until)).day ?? 0) + 1
        return recent(known, count: min(30, max(7, days)), until: until, calendar: calendar)
    }
}

/// Bytes for each day. Hovering names a day and clicking explains it.
struct DayChart: View {
    let days: [DayBytes]
    var usual: UInt64?
    var tint: Color = Style.first
    var height: CGFloat = 84
    var title: String?
    let open: (Date) -> Void
    @State private var hovered: Date?

    private func middle(_ day: Date) -> Date { day.addingTimeInterval(43200) }

    var body: some View {
        let focus = days.first { $0.day == hovered }
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title ?? "Last \(days.count) days", trailing: focus.map { "\($0.day.formatted(.dateTime.weekday().day().month())), \(Readable.bytes($0.bytes))" }
                         ?? usual.map { "Usual day \(Readable.bytes($0))" })
                .monospacedDigit()
            Chart {
                ForEach(days) { item in
                    BarMark(x: .value("Day", item.day, unit: .day), y: .value("Written", Double(item.bytes) / 1e9), width: .ratio(0.72))
                        .foregroundStyle(tint.opacity(item.day == hovered ? 1 : item.day == days.last?.day ? 0.85 : 0.4))
                        .cornerRadius(3)
                        .accessibilityLabel(item.day.formatted(.dateTime.weekday(.wide).day().month()))
                        .accessibilityValue(Readable.bytes(item.bytes))
                }
                if let usual {
                    RuleMark(y: .value("Usual day", Double(usual) / 1e9))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3])).foregroundStyle(Color.primary.opacity(0.55))
                        .accessibilityHidden(true)
                }
            }
            .chartXAxis {
                // Fourteen days fit a letter each. Longer spans name the first of each week.
                AxisMarks(values: (days.count <= 14 ? days : days.enumerated().filter { ($0.offset - days.count + 1) % 7 == 0 }.map(\.element)).map { middle($0.day) }) { value in
                    AxisValueLabel(anchor: .top) {
                        if let date = value.as(Date.self) {
                            Text(date.formatted(days.count <= 14 && height < 100 ? .dateTime.weekday(.narrow) : .dateTime.day().month(.abbreviated))).font(.caption2)
                        }
                    }
                }
            }
            .chartYAxis {
                if height >= 100 {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                        AxisValueLabel { if let number = value.as(Double.self) { Text("\(number.formatted()) GB") } }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { box in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let point) = phase { hovered = day(at: point, proxy, box) } else { hovered = nil }
                        }
                        .onTapGesture { point in if let day = day(at: point, proxy, box) { open(day) } }
                }
            }
            .frame(height: height)
            .padding(.top, height >= 100 ? 8 : 0)
        }
    }

    private func day(at point: CGPoint, _ proxy: ChartProxy, _ box: GeometryProxy) -> Date? {
        guard let frame = proxy.plotFrame, let date: Date = proxy.value(atX: point.x - box[frame].minX) else { return nil }
        let day = Calendar.current.startOfDay(for: date)
        return days.contains { $0.day == day && $0.bytes > 0 } ? day : nil
    }
}
