import AppKit
import SwiftUI
import WritewakeCore

enum Style {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: 1)
        })
    }

    // The palette of writewake.com. The site is light only, so the dark values are the app's own.
    static let ground = pair(0xF6FCFC, 0x00171F)
    static let raised = pair(0xE6F2F4, 0x0B2A34)
    static let line = pair(0xD0E0E3, 0x1D373F)
    static let ink = pair(0x0A1B20, 0xF6FCFC)
    static let muted = pair(0x455D63, 0xB0C3C7)
    static let accent = pair(0x006D7D, 0x81CDD1)

    // The sea, from the deep to the shore.
    static let abyss = pair(0x00171F, 0x00171F)
    static let deep = pair(0x003D4B, 0x003340)
    static let teal = pair(0x006D7D, 0x005766)
    static let foam = pair(0x81CDD1, 0x003D4B)

    // Series colours are checked for colour-blind separation in both appearances: two steps of
    // the sea, and one warm colour for swapping. Grey is reserved for everything that is not named.
    static let first = pair(0x006D7D, 0x2196A7)
    static let second = pair(0x56AFB3, 0x81CDD1)
    static let swap = pair(0xDB703B, 0xE57F4F)
    static let rest = pair(0xBCCACD, 0x3A5158)

    static let warning = pair(0xB25000, 0xFFB340)
    static let good = pair(0x006D7D, 0x81CDD1)

    static let gutter: CGFloat = 16
}

extension ActivityLevel {
    var isHigh: Bool { self == .high || self == .veryHigh }
}

/// The wake from the writewake symbol: one write and the three waves it leaves.
struct Wake: Shape {
    var wave: Int

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 180
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: rect.midX + x * scale, y: rect.midY + y * scale) }
        var path = Path()
        switch wave {
        case 0:
            path.move(to: point(0, -65)); path.addLine(to: point(0, -34))
            path.move(to: point(-76, 8)); path.addQuadCurve(to: point(0, -34), control: point(-32, 2))
            path.addQuadCurve(to: point(76, 8), control: point(32, 2))
        case 1:
            path.move(to: point(-76, 42)); path.addQuadCurve(to: point(0, 2), control: point(-33, 36))
            path.addQuadCurve(to: point(76, 42), control: point(33, 36))
        default:
            path.move(to: point(-52, 66)); path.addQuadCurve(to: point(0, 36), control: point(-26, 59))
            path.addQuadCurve(to: point(52, 66), control: point(26, 59))
        }
        return path
    }
}

struct WakeMark: View {
    var size: CGFloat = 18
    var body: some View {
        ZStack {
            ForEach(0..<3) { wave in
                Wake(wave: wave).stroke(style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round))
                    .opacity([1, 0.65, 0.4][wave])
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum StatusIcon {
    /// A template image, so macOS colours it for any menu bar. A dot marks something to look at.
    @MainActor static func image(attention: Bool, dimmed: Bool) -> NSImage {
        let size = NSSize(width: 20, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let box = CGRect(x: 0.5, y: -0.5, width: 19, height: 19)
            context.setLineWidth(1.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for wave in 0..<3 {
                context.setStrokeColor(NSColor.black.withAlphaComponent([1, 0.7, 0.45][wave] * (dimmed ? 0.5 : 1)).cgColor)
                context.addPath(Wake(wave: wave).path(in: box).cgPath)
                context.strokePath()
            }
            if attention {
                context.setBlendMode(.clear)
                context.fillEllipse(in: CGRect(x: 12.5, y: 0, width: 7.5, height: 7.5))
                context.setBlendMode(.normal)
                context.setFillColor(NSColor.black.cgColor)
                context.fillEllipse(in: CGRect(x: 14, y: 1.5, width: 4.5, height: 4.5))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The app's own icon where macOS can find it, otherwise a symbol for the kind of work.
struct SourceIcon: View {
    let bundle: String?
    let category: SourceCategory
    let kind: SourceKind
    var size: CGFloat = 18

    @MainActor private static var cache: [String: NSImage?] = [:]

    @MainActor private var icon: NSImage? {
        guard kind == .app, let bundle else { return nil }
        if let known = Self.cache[bundle] { return known }
        let image = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle).map { NSWorkspace.shared.icon(forFile: $0.path) }
        Self.cache[bundle] = image
        return image
    }

    private var symbol: String {
        switch category {
        case .memory: "memorychip"
        case .indexing: "magnifyingglass"
        case .backup: "clock.arrow.circlepath"
        case .sync: "arrow.triangle.2.circlepath"
        case .updates: "arrow.down.circle"
        case .browser: "globe"
        case .photos: "photo"
        case .logging: "doc.text"
        case .fileSystem: "internaldrive"
        case .security: "lock.shield"
        case .other: kind == .tool ? "terminal" : kind == .app ? "app" : "gearshape"
        }
    }

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable().interpolation(.high) }
            else {
                Image(systemName: symbol).font(.system(size: size * 0.66)).foregroundStyle(Style.muted)
                    .frame(width: size, height: size)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Name, amount and a thin bar for comparing rows at a glance.
struct WriterRow: View {
    let name: String
    let bytes: UInt64
    let largest: UInt64
    var detail: String?
    var tint: Color = Style.first
    var icon: SourceIcon?

    var body: some View {
        HStack(spacing: 10) {
            if let icon { icon }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name).lineLimit(1).truncationMode(.middle)
                    if let detail { Text(detail).font(.caption).foregroundStyle(Style.muted).lineLimit(1).layoutPriority(-1) }
                    Spacer(minLength: 8)
                    Text(Readable.bytes(bytes)).monospacedDigit().fontWeight(.medium).fixedSize()
                }
                GeometryReader { box in
                    let share = largest == 0 ? 0 : Double(bytes) / Double(largest)
                    Rectangle().fill(tint).frame(width: max(2, box.size.width * share))
                }
                .frame(height: 3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(Readable.bytes(bytes))" + (detail.map { ", " + $0 } ?? ""))
    }
}

struct SectionTitle: View {
    let text: String
    var trailing: String?
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            SideLabel(text)
            Spacer()
            if let trailing { Text(trailing).font(.caption).foregroundStyle(Style.muted) }
        }
    }
}

/// Something is wrong, what it means and what to do about it.
struct Notice: View {
    let title: String
    let message: String
    var action: (title: String, run: () -> Void)?
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Style.warning).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.semibold)
                Text(message).font(.callout).foregroundStyle(Style.muted).fixedSize(horizontal: false, vertical: true)
                if let action { Button(action.title, action: action.run).buttonStyle(SeaButton()).padding(.top, 6) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Style.warning.opacity(0.10))
        .overlay(alignment: .leading) { Rectangle().fill(Style.warning).frame(width: 2) }
        .accessibilityElement(children: .contain)
    }
}
