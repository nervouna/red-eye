import AppKit
import SwiftUI

public enum RedEyeBrand {
    public static let accent = adaptive(light: 0xC83E2B, dark: 0xE55A45)
    static let working = adaptive(light: 0x2F855A, dark: 0x48BB78)
    static let needsInput = adaptive(light: 0xC67D1A, dark: 0xE5A03A)
    static let windowCanvas = adaptive(light: 0xFFFFFF, dark: 0x16171A)
    static let canvasSurface = windowCanvas
    static let elevatedSurface = adaptive(light: 0xF8F9FA, dark: 0x1E2024)
    static let cardSurface = adaptive(light: 0xF4F5F7, dark: 0x222429)
    static let codeSurface = adaptive(light: 0xF5F6F8, dark: 0x1C1E22)
    static let subtleSurface = adaptive(light: 0x000000, dark: 0xFFFFFF, lightOpacity: 0.05, darkOpacity: 0.06)
    static let diffAddedBackground = adaptive(light: 0x2F855A, dark: 0x48BB78, lightOpacity: 0.12, darkOpacity: 0.15)
    static let diffAddedForeground = adaptive(light: 0x226844, dark: 0x68D391)
    static let diffRemovedBackground = adaptive(light: 0xC83E2B, dark: 0xE55A45, lightOpacity: 0.11, darkOpacity: 0.16)
    static let diffRemovedForeground = adaptive(light: 0xA32F20, dark: 0xFC8181)
    static let subtleBorder = adaptive(light: 0x000000, dark: 0xFFFFFF, lightOpacity: 0.09, darkOpacity: 0.10)
    static let hairline = adaptive(light: 0x000000, dark: 0xFFFFFF, lightOpacity: 0.07, darkOpacity: 0.08)
    static let sidebarSelection = adaptive(light: 0xFFFFFF, dark: 0xFFFFFF, lightOpacity: 0.85, darkOpacity: 0.12)
    static let sidebarSelectedCard = adaptive(light: 0xFFFFFF, dark: 0xFFFFFF, darkOpacity: 0.12)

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
    static let controlHeight: CGFloat = CGFloat(WindowLayoutPolicy.chromeControlWidth)
    static let chromeControlSpacing: CGFloat = CGFloat(WindowLayoutPolicy.chromeControlSpacing)
    static let headerHeight: CGFloat = CGFloat(WindowLayoutPolicy.headerHeight)
    static let sendCircle: CGFloat = 28
    static let paperInset: CGFloat = 6
    static let inspectorSectionSpacing: CGFloat = 20
    static let trafficLightClearance: CGFloat = CGFloat(WindowLayoutPolicy.trafficLightClearance)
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
