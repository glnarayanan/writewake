import SwiftUI
import WritewakeCore

/// Deep water at the top that melts into the page, like the opening of writewake.com.
/// It is a still picture: a monitor of quiet costs should not animate.
struct Sea: View {
    var body: some View {
        MeshGradient(width: 4, height: 5, points: [
            [0, 0], [0.33, 0], [0.67, 0], [1, 0],
            [0, 0.62], [0.30, 0.64], [0.68, 0.66], [1, 0.56],
            [0, 0.77], [0.32, 0.78], [0.70, 0.79], [1, 0.71],
            [0, 0.88], [0.34, 0.90], [0.72, 0.90], [1, 0.85],
            [0, 1], [0.33, 1], [0.67, 1], [1, 1]
        ], colors: [
            Style.abyss, Style.abyss, Style.abyss, Style.abyss,
            Style.deep, Style.abyss, Style.abyss, Style.deep,
            Style.teal, Style.deep, Style.deep, Style.teal,
            Style.foam, Style.teal, Style.teal, Style.foam,
            Style.ground, Style.ground, Style.ground, Style.ground
        ])
        .overlay { Self.grain.resizable(resizingMode: .tile).opacity(0.07).blendMode(.overlay).mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.45), .init(color: .black, location: 0.75), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)) }
        .accessibilityHidden(true)
    }

    /// Film grain, which also hides banding in the dark part.
    private static let grain: Image = {
        let side = 128
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        let pixels = (0..<side * side).map { _ -> UInt8 in
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return UInt8(truncatingIfNeeded: seed >> 24)
        }
        let image = CGDataProvider(data: Data(pixels) as CFData).flatMap {
            CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: [], provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        return image.map { Image(decorative: $0, scale: 2) } ?? Image(systemName: "circle")
    }()
}

/// The top of a page: white words on the sea. The page below starts where the water ends.
struct Masthead<Content: View>: View {
    var shore: CGFloat = 56
    @ViewBuilder let content: Content

    var body: some View {
        content
            .foregroundStyle(.white, .white.opacity(0.78))
            // Colours that follow the appearance must suit the dark water in both.
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .top) {
                Sea().padding(.bottom, -shore)
                    // Behind the toolbar and the panel's arrow, and when scrolling past the top.
                    .background(alignment: .top) { Style.abyss.frame(height: 600).offset(y: -599) }
            }
    }
}

/// The site's small label: three slashes, then capitals.
struct SideLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text("/// " + text.uppercased()).font(.system(size: 10.5, weight: .medium)).kerning(0.2).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text).accessibilityAddTraits(.isHeader)
    }
}

/// A large, light heading whose key words lean forward.
struct Headline: View {
    let text: String
    var emphasis: String?
    var size: CGFloat = 28

    var body: some View {
        Text(Self.styled(text, emphasis: emphasis, size: size)).kerning(-size * 0.018)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
    }

    static func styled(_ text: String, emphasis: String?, size: CGFloat) -> AttributedString {
        var styled = AttributedString(text)
        styled.font = .system(size: size)
        if let emphasis, let range = styled.range(of: emphasis) { styled[range].font = .system(size: size, weight: .semibold).italic() }
        return styled
    }
}

/// A figure with its unit set smaller and in the accent colour.
struct Figure: View {
    let text: String
    var size: CGFloat = 44

    var body: some View {
        let parts = text.split(separator: " ", maxSplits: 1)
        HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
            Text(parts.first ?? "").font(.system(size: size)).kerning(-size * 0.03)
            if parts.count > 1 { Text(parts[1]).font(.system(size: size * 0.55)).foregroundStyle(Style.accent) }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// A label beside its content, or above it in a narrow window.
struct LabeledSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                SideLabel(title).frame(width: 128, alignment: .leading)
                column.frame(minWidth: 440, idealWidth: 440, maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 12) {
                SideLabel(title)
                column.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var column: some View { VStack(alignment: .leading, spacing: 10) { content } }
}

/// A page in the window: the masthead, then labelled sections on the same grid.
struct SeaPage<Top: View, Content: View>: View {
    @ViewBuilder let top: Top
    @ViewBuilder let content: Content
    @State private var ashore = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Masthead(shore: 72) { grid { top }.padding(.top, 14).padding(.bottom, 30) }
                grid { VStack(alignment: .leading, spacing: 40) { content } }.padding(.top, 78).padding(.bottom, 40)
            }
        }
        // The toolbar floats on the water, and turns solid once the page is scrolled under it.
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 24 } action: { ashore = $1 }
        .overlay(alignment: .top) {
            if ashore { Rectangle().fill(Style.line).frame(height: 1).background(Style.ground, ignoresSafeAreaEdges: .top) }
        }
    }

    private func grid(@ViewBuilder _ content: () -> some View) -> some View {
        content().padding(.horizontal, 28).frame(maxWidth: 880, alignment: .leading).frame(maxWidth: .infinity)
    }
}

/// The site's button: ink on a light page, white on a dark one.
struct SeaButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let dark = scheme == .dark
        configuration.label.font(.callout.weight(.medium)).lineLimit(1)
            .foregroundStyle(dark ? Color(red: 0.04, green: 0.11, blue: 0.13) : .white)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(dark ? AnyShapeStyle(.white) : AnyShapeStyle(LinearGradient(colors: [Color(red: 0.05, green: 0.22, blue: 0.27), Style.abyss], startPoint: .top, endPoint: .bottom)),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(dark ? 0.12 : 0)) }
            .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
            .opacity(enabled ? configuration.isPressed ? 0.8 : 1 : 0.45)
    }
}

/// A quiet link with a chevron.
struct SeaLink: View {
    let title: String
    let run: () -> Void
    var body: some View {
        Button(action: run) {
            HStack(spacing: 5) {
                Text(title).fontWeight(.medium)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(Style.accent)
    }
}

extension View {
    /// The page's colours. Secondary text everywhere below takes the muted tone.
    func seaColours() -> some View { foregroundStyle(Style.ink, Style.muted, Style.muted.opacity(0.7)).tint(Style.accent) }
}

extension Overview {
    /// The words of the verdict that carry the answer.
    var verdictEmphasis: String? {
        switch level {
        case .learning: "normal"
        case .quiet: "Quieter"
        case .typical: "usual range"
        case .high: "Higher"
        case .veryHigh: "Much higher"
        }
    }
}
