import AppKit
import SwiftUI

public enum RedEyeBrand {
    public static let accent = adaptive(light: 0xC83E2B, dark: 0xE55A45)
    static let working = adaptive(light: 0x2F855A, dark: 0x48BB78)
    static let needsInput = adaptive(light: 0xC67D1A, dark: 0xE5A03A)
    static let canvasSurface = adaptive(light: 0xFFFFFF, dark: 0x16171A)
    static let subtleSurface = adaptive(light: 0x000000, dark: 0xFFFFFF, lightOpacity: 0.05, darkOpacity: 0.06)
    static let sidebarSelectedCard = adaptive(light: 0xFFFFFF, dark: 0xFFFFFF, darkOpacity: 0.12)
    static let hairline = adaptive(light: 0x000000, dark: 0xFFFFFF, lightOpacity: 0.07, darkOpacity: 0.08)

    private static func adaptive(
        light: UInt32,
        dark: UInt32,
        lightOpacity: CGFloat = 1,
        darkOpacity: CGFloat = 1
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            if appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
                return rgb(dark, opacity: darkOpacity)
            }
            return rgb(light, opacity: lightOpacity)
        })
    }

    private static func rgb(_ hex: UInt32, opacity: CGFloat) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: opacity
        )
    }
}

enum RedEyeMetrics {
    static let paperRadius: CGFloat = 11
    static let controlRadius: CGFloat = 8
    static let controlHeight: CGFloat = 26
    static let sendCircle: CGFloat = 28
    static let paperInset: CGFloat = 6
    static let inspectorSectionSpacing: CGFloat = 20
    static let trafficLightClearance: CGFloat = 76
}

struct VisualEffectSurface: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = .followsWindowActiveState
    }
}

struct SplitPaneBounds: PreferenceKey {
    enum Pane: Hashable {
        case conversations
        case paper
        case sessionInfo
    }

    static var defaultValue: [Pane: Anchor<CGRect>] { [:] }

    static func reduce(value: inout [Pane: Anchor<CGRect>], nextValue: () -> [Pane: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, newest in newest }
    }
}

extension View {
    func splitPaneBounds(_ pane: SplitPaneBounds.Pane) -> some View {
        anchorPreference(key: SplitPaneBounds.self, value: .bounds) { [pane: $0] }
    }
}

struct SplitDividerCover: View {
    let bounds: [SplitPaneBounds.Pane: Anchor<CGRect>]

    var body: some View {
        GeometryReader { geometry in
            if let paper = bounds[.paper] {
                let center = geometry[paper]
                if let leading = bounds[.conversations] {
                    cover(from: geometry[leading].maxX, to: center.minX, height: geometry.size.height)
                }
                if let trailing = bounds[.sessionInfo] {
                    cover(from: center.maxX, to: geometry[trailing].minX, height: geometry.size.height)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func cover(from start: CGFloat, to end: CGFloat, height: CGFloat) -> some View {
        if end > start {
            VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow)
                .frame(width: end - start, height: height)
                .offset(x: start)
        }
    }
}

struct NeutralIconForeground: ViewModifier {
    var emphasis: Color?
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .foregroundStyle(emphasis ?? (isEnabled && isHovered ? Color.primary : Color.secondary))
            .onHover { isHovered = $0 }
    }
}

struct ConversationStatusSymbol: View {
    let symbol: String
    let color: Color
    let label: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .frame(width: 14, height: 14)
            .accessibilityLabel(label)
            .help(label)
    }
}

enum CompactRelativeTimeFormatter {
    static func format(
        _ date: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> String {
        guard date != .distantPast else { return "" }
        let age = now.timeIntervalSince(date)
        if age < 60 { return "now" }
        if age < 3_600 { return "\(Int(age / 60))m" }
        if age < 86_400 { return "\(Int(age / 3_600))h" }
        if age < 604_800 { return "\(Int(age / 86_400))d" }
        if age < 2_419_200 { return "\(Int(age / 604_800))w" }

        let format = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(format.month(.abbreviated).day())
        }
        return date.formatted(format.year(.twoDigits).month(.abbreviated).day())
    }
}

struct InspectorSectionBlock<Content: View, Actions: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 9)
                        Text(title)
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                actions()
            }
            if isExpanded { content() }
        }
    }
}

struct TokenProportions: Equatable {
    let input: Double
    let output: Double
    let cache: Double

    init?(input: Int, output: Int, cacheRead: Int, cacheWrite: Int) {
        let input = Double(max(0, input))
        let output = Double(max(0, output))
        let cache = Double(max(0, cacheRead)) + Double(max(0, cacheWrite))
        let total = input + output + cache
        guard total > 0 else { return nil }
        self.input = input / total
        self.output = output / total
        self.cache = cache / total
    }
}
