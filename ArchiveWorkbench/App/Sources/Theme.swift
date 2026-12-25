import AppKit
import SwiftUI

/// Visual KV v1.0 (Kangzhe Design 8.0 Liquid Glass).
///
/// Color values live in `design-tokens.json` and are generated into
/// `Assets.xcassets` by `Scripts/make_theme.py` with both Light and Dark
/// appearances. Swift code references semantic roles only.
///
/// Material separation (LG-01 / LG-02):
/// - Shell chrome, fused 52pt title bar, welcome/lock cards, and overlays use
///   native Liquid Glass with a 1px refractive rim and soft ambient shadow.
/// - Dense reading surfaces (NSTableView, gallery content, QuickLook preview)
///   use opaque high-scatter `dataSurface` / `dataSubtle` grounds with zero
///   blur stacking and zero colored edge bars.
enum Theme {
    /// Every semantic color set generated into the asset catalog (excluding `AccentColor`).
    static let names = [
        "canvas", "dataSurface", "dataSubtle", "elevated",
        "chromeBg", "glassCardTop", "glassCardMid", "glassCardBottom",
        "glassThin", "rimBorder", "specularHighlight",
        "line", "lineStrong", "divider",
        "ink", "ink2", "ink3", "ink4",
        "accent", "accentHover", "accentActive", "inkOnAccent",
        "accentSoft", "accentLine", "focusRing", "rowHover", "rowSelected",
        "risk", "riskSoft", "riskLine",
        "high", "highSoft", "highLine",
        "warn", "warnSoft", "warnLine",
        "info", "infoSoft", "infoLine",
        "ok", "okSoft", "okLine",
        "shadow", "brandAnchor", "well",
    ]

    /// Colors intentionally kept identical across Light and Dark appearances.
    static let sameInBothLooks: Set<String> = ["brandAnchor"]

    private static func color(_ name: String) -> Color { Color(name) }

    // MARK: Surfaces

    static let canvas = color("canvas")
    static let dataSurface = color("dataSurface")
    static let dataSubtle = color("dataSubtle")
    static let elevated = color("elevated")

    // MARK: Glass

    static let chromeBg = color("chromeBg")
    static let glassCardTop = color("glassCardTop")
    static let glassCardMid = color("glassCardMid")
    static let glassCardBottom = color("glassCardBottom")
    static let glassThin = color("glassThin")
    static let rimBorder = color("rimBorder")
    static let specularHighlight = color("specularHighlight")

    static let glassCardGradient = LinearGradient(
        colors: [glassCardTop, glassCardMid, glassCardBottom],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: Borders

    static let line = color("line")
    static let lineStrong = color("lineStrong")
    static let divider = color("divider")

    // MARK: Ink

    static let ink = color("ink")
    static let ink2 = color("ink2")
    static let ink3 = color("ink3")
    static let ink4 = color("ink4")

    // MARK: Interactive (Deep Cobalt Blue)

    static let accent = color("accent")
    static let accentHover = color("accentHover")
    static let accentActive = color("accentActive")
    static let inkOnAccent = color("inkOnAccent")
    static let accentSoft = color("accentSoft")
    static let accentLine = color("accentLine")
    static let focusRing = color("focusRing")
    static let rowHover = color("rowHover")
    static let rowSelected = color("rowSelected")

    // MARK: Semantic Alerts (Warm Red / Orange Reserved)

    static let risk = color("risk")
    static let riskSoft = color("riskSoft")
    static let riskLine = color("riskLine")
    static let high = color("high")
    static let highSoft = color("highSoft")
    static let highLine = color("highLine")
    static let warn = color("warn")
    static let warnSoft = color("warnSoft")
    static let warnLine = color("warnLine")
    static let info = color("info")
    static let infoSoft = color("infoSoft")
    static let infoLine = color("infoLine")
    static let ok = color("ok")
    static let okSoft = color("okSoft")
    static let okLine = color("okLine")

    // MARK: Ambient & Track

    static let shadow = color("shadow")
    static let brandAnchor = color("brandAnchor")
    static let well = color("well")

    // MARK: Typography (Modern Sans-Serif + Tabular Mono)

    static let hero = Font.system(size: 22, weight: .semibold)
    static let display = Font.system(size: 20, weight: .semibold)
    static let detailTitle = Font.system(size: 18, weight: .semibold)
    static let title = Font.system(size: 16, weight: .semibold)
    static let section = Font.system(size: 15, weight: .semibold)
    static let cardTitle = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 12)
    static let micro = Font.system(size: 11)
    static let mono = Font.system(size: 12, design: .monospaced)

    // MARK: 4-Step Radius Scale & Chrome Measures

    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 16

    static let barHeight: CGFloat = 52
    static let buttonHeight: CGFloat = 30
    static let outerPadding: CGFloat = 12
    static let trafficLightInset: CGFloat = 78

    static let bodyLineSpacing: CGFloat = 3.0
    static let dialogLineSpacing: CGFloat = 4.5

    /// Named colors for AppKit views (NSTableView, NSWindow).
    static func ns(_ name: String) -> NSColor {
        NSColor(named: NSColor.Name(name)) ?? .labelColor
    }
}

/// Primary filled action button: solid deep cobalt blue, at most one per view.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let fill = configuration.isPressed ? Theme.accentActive : (hovering ? Theme.accentHover : Theme.accent)
        let shape = RoundedRectangle(cornerRadius: Theme.radiusMD)
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.inkOnAccent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 13)
            .frame(minHeight: Theme.buttonHeight)
            .background {
                shape
                    .fill(fill)
                    .overlay(alignment: .top) {
                        Capsule()
                            .fill(Theme.specularHighlight.opacity(scheme == .dark ? 0.35 : 0.28))
                            .frame(height: 1)
                            .padding(.horizontal, 10)
                    }
                    .clipShape(shape)
            }
            .shadow(
                color: Theme.accent.opacity(scheme == .dark ? (hovering ? 0.36 : 0.22) : (hovering ? 0.30 : 0.18)),
                radius: hovering ? 6 : 2,
                y: hovering ? 3 : 1
            )
            .opacity(isEnabled ? 1 : 0.48)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 0.5 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// Destructive confirm action button for confirmation sheets.
struct DangerPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.radiusMD)
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.inkOnAccent)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 13)
            .frame(minHeight: Theme.buttonHeight)
            .background {
                shape
                    .fill(Theme.risk)
                    .brightness(configuration.isPressed ? -0.06 : (hovering ? 0.05 : 0))
                    .overlay(alignment: .top) {
                        Capsule()
                            .fill(Theme.specularHighlight.opacity(scheme == .dark ? 0.28 : 0.25))
                            .frame(height: 1)
                            .padding(.horizontal, 10)
                    }
                    .clipShape(shape)
            }
            .shadow(color: Theme.risk.opacity(hovering ? 0.30 : 0.16), radius: hovering ? 6 : 2, y: hovering ? 3 : 1)
            .opacity(isEnabled ? 1 : 0.48)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// Secondary outlined button with monotonic Dark elevation.
struct SecondaryButtonStyle: ButtonStyle {
    var small = false
    var on = false
    var danger = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let radius = small ? Theme.radiusSM : Theme.radiusMD
        let restFill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        let hoverFill = scheme == .dark ? Theme.elevated : Theme.dataSubtle
        let fill: Color = on ? Theme.accentSoft : (danger && hovering ? Theme.riskSoft : (hovering ? hoverFill : restFill))
        let border: Color = on ? Theme.accentLine : (danger ? Theme.riskLine : (hovering ? Theme.lineStrong : Theme.line))
        let fg: Color = danger ? Theme.risk : (on ? Theme.accent : Theme.ink)

        configuration.label
            .font(small ? Theme.caption.weight(.medium) : Theme.body.weight(.medium))
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, small ? 10 : 12)
            .frame(minHeight: small ? 24 : Theme.buttonHeight)
            .background(fill, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(border))
            .opacity(isEnabled ? 1 : 0.48)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 0.5 : 0)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Compact 32x32 toolbar icon button.
struct IconButtonStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(on ? Theme.accent : (hovering ? Theme.ink : Theme.ink2))
            .frame(width: 30, height: 30)
            .background(on ? Theme.accentSoft : (hovering ? Theme.rowHover : .clear), in: .rect(cornerRadius: Theme.radiusSM))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSM)
                    .strokeBorder(on ? Theme.accentLine : .clear)
            )
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Pill-shaped segmented control with an elevated active thumb.
struct Segmented<Choice: Hashable, Label: View>: View {
    @Binding var selection: Choice
    let choices: [Choice]
    let name: (Choice) -> String
    @ViewBuilder let label: (Choice) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { choice in
                Segment(chosen: choice == selection, name: name(choice)) { selection = choice } label: {
                    label(choice)
                }
            }
        }
        .font(Theme.caption.weight(.medium))
        .padding(3)
        .background(Theme.dataSubtle, in: .capsule)
        .overlay(Capsule().strokeBorder(Theme.line))
    }

    private struct Segment<SegmentLabel: View>: View {
        let chosen: Bool
        let name: String
        let choose: () -> Void
        @ViewBuilder let label: () -> SegmentLabel
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            Button(action: choose) { label() }
                .buttonStyle(.plain)
                .foregroundStyle(chosen ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(chosen ? Theme.elevated : .clear, in: .capsule)
                .shadow(
                    color: chosen ? (scheme == .dark ? Color.black.opacity(0.36) : Theme.shadow.opacity(0.10)) : .clear,
                    radius: scheme == .dark ? 3 : 1.5,
                    y: 1
                )
                .onHover { hovering = $0 }
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }
}

/// Compact capsule label for counts and archive format tags.
struct Pill: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(Theme.micro.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(accent ? Theme.accent : Theme.ink3)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(accent ? Theme.accentSoft : Theme.dataSubtle, in: .capsule)
            .overlay(Capsule().strokeBorder(accent ? Theme.accentLine : Theme.line))
    }
}

/// Small semantic status badge using the 4pt (`radiusXS`) corner radius.
struct Badge: View {
    enum Tone {
        case plain, accent, ok, high, warn, risk, info

        var colors: (ink: Color, ground: Color, border: Color) {
            switch self {
            case .plain: (Theme.ink2, Theme.dataSubtle, Theme.line)
            case .accent: (Theme.accent, Theme.accentSoft, Theme.accentLine)
            case .ok: (Theme.ok, Theme.okSoft, Theme.okLine)
            case .high: (Theme.high, Theme.highSoft, Theme.highLine)
            case .warn: (Theme.warn, Theme.warnSoft, Theme.warnLine)
            case .risk: (Theme.risk, Theme.riskSoft, Theme.riskLine)
            case .info: (Theme.info, Theme.infoSoft, Theme.infoLine)
            }
        }
    }

    let text: String
    var tone: Tone = .plain

    init(_ text: String, tone: Tone = .plain) {
        self.text = text
        self.tone = tone
    }

    var body: some View {
        Text(text)
            .font(Theme.micro.weight(.medium))
            .foregroundStyle(tone.colors.ink)
            .padding(.horizontal, 6)
            .frame(height: 19)
            .background(tone.colors.ground, in: .rect(cornerRadius: Theme.radiusXS))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusXS).strokeBorder(tone.colors.border))
    }
}

/// Selectable chip button for recents and default-app format chips.
struct ChipButtonStyle: ButtonStyle {
    var selected = false
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let restFill = selected ? Theme.okSoft : (scheme == .dark ? Theme.dataSubtle : Theme.dataSurface)
        let hoverFill = selected ? Theme.okSoft : (scheme == .dark ? Theme.elevated : Theme.dataSubtle)
        let border = selected ? Theme.okLine : (hovering ? Theme.accentLine : Theme.lineStrong)
        let fg = selected ? Theme.ok : (hovering ? Theme.ink : Theme.ink2)

        configuration.label
            .font(Theme.caption.weight(selected ? .semibold : .medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(hovering ? hoverFill : restFill, in: .capsule)
            .overlay(Capsule().strokeBorder(border))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Text input wrapper with KV v1.0 focus ring and 6pt radius.
struct FamilyField<Content: View>: View {
    var autofocus = false
    @ViewBuilder let content: () -> Content
    @FocusState private var focused: Bool

    var body: some View {
        FieldChrome(focused: focused) {
            content()
                .focused($focused)
                .focusEffectDisabled()
        }
        .onAppear { if autofocus { focused = true } }
    }
}

/// Styled chrome around a SwiftUI or AppKit text input control.
struct FieldChrome<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let fill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        content()
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(fill, in: .rect(cornerRadius: Theme.radiusSM))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusSM)
                    .strokeBorder(focused ? Theme.accent : (hovering ? Theme.lineStrong : Theme.line))
            )
            .padding(3)
            .background(focused ? AnyShapeStyle(Theme.focusRing) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Theme.radiusSM + 3))
            .padding(-3)
            .onHover { hovering = $0 }
    }
}

/// Square checkbox with deep cobalt fill and appearance-aware checkmark ink.
struct CheckboxStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let offFill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(configuration.isOn ? Theme.inkOnAccent : .clear)
                    .frame(width: 16, height: 16)
                    .background(configuration.isOn ? Theme.accent : offFill, in: .rect(cornerRadius: Theme.radiusXS))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusXS)
                            .strokeBorder(configuration.isOn ? Theme.accent : Theme.lineStrong, lineWidth: 1)
                    )
                if showsLabel { configuration.label }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.48)
    }
}

/// Custom dropdown menu aligned to the KV v1.0 control height and radius.
struct DropDown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let fill = scheme == .dark
            ? (hovering ? Theme.elevated : Theme.dataSubtle)
            : (hovering ? Theme.dataSubtle : Theme.dataSurface)
        Menu {
            Picker("", selection: $selection) {
                ForEach(options, id: \.self) { value in
                    Text(title(value)).tag(value)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(title(selection))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .font(Theme.body)
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .frame(height: Theme.buttonHeight)
            .background(fill, in: .rect(cornerRadius: Theme.radiusMD))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusMD).strokeBorder(hovering ? Theme.lineStrong : Theme.line))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 && isEnabled }
        .opacity(isEnabled ? 1 : 0.48)
    }
}

/// Wrapping horizontal layout used for chips and tags.
struct Flow: Layout {
    var spacing: CGFloat = 8
    var centred = false
    private let widest: CGFloat = 280

    private struct Line {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func lines(width: CGFloat, subviews: Subviews) -> [Line] {
        var lines = [Line()]
        for index in subviews.indices {
            let wanted = subviews[index].sizeThatFits(.unspecified).width
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: min(wanted, widest), height: nil))
            if !lines[lines.count - 1].items.isEmpty, lines[lines.count - 1].width + spacing + size.width > width {
                lines.append(Line())
            }
            let line = lines.count - 1
            lines[line].items.append((index, size))
            lines[line].width += (lines[line].items.count > 1 ? spacing : 0) + size.width
            lines[line].height = max(lines[line].height, size.height)
        }
        return lines
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = self.lines(width: proposal.width ?? widest, subviews: subviews)
        return CGSize(
            width: proposal.width ?? (lines.map(\.width).max() ?? 0),
            height: lines.reduce(0) { $0 + $1.height } + CGFloat(max(0, lines.count - 1)) * spacing
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(width: bounds.width, subviews: subviews) {
            var x = bounds.minX + (centred ? (bounds.width - line.width) / 2 : 0)
            for (index, size) in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }
}

/// Thin progress bar using `well` track and deep cobalt fill.
struct Meter: View {
    let value: Double

    var body: some View {
        GeometryReader { frame in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                Capsule().fill(Theme.accent).frame(width: max(4, frame.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 4)
    }
}

/// 1px semantic divider line.
struct Rule: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// Single-row 52pt Liquid Glass bar, merged with the window traffic lights when `mergedTitleBar` is true.
struct Bar<Content: View>: View {
    var mergedTitleBar = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 12) {
            content()
        }
        .frame(height: Theme.barHeight)
        .padding(.leading, mergedTitleBar ? Theme.trafficLightInset : 14)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity)
        .background {
            ZStack {
                if mergedTitleBar {
                    TitleBarDoubleClickHandler()
                }
                Rectangle()
                    .fill(Theme.chromeBg)
                    .glassEffect(.regular, in: .rect)
            }
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                Capsule()
                    .fill(Theme.specularHighlight)
                    .frame(width: proxy.size.width * 0.28, height: 1)
                    .padding(.leading, mergedTitleBar ? Theme.trafficLightInset : 16)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.divider).frame(height: 1)
        }
    }
}

/// Handles standard macOS title-bar double-click action on empty areas of the fused 52pt bar.
private struct TitleBarDoubleClickHandler: NSViewRepresentable {
    func makeNSView(context: Context) -> DoubleClickView { DoubleClickView() }
    func updateNSView(_ nsView: DoubleClickView, context: Context) {}

    final class DoubleClickView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2, let window else {
                super.mouseDown(with: event)
                return
            }
            let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
            switch action {
            case "Minimize":
                window.performMiniaturize(nil)
            case "None":
                break
            default:
                window.performZoom(nil)
            }
        }
    }
}

/// App icon and title at the leading edge of the fused bar.
struct Brand: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: Icons.appIcon)
                .resizable()
                .frame(width: 24, height: 24)
                .clipShape(.rect(cornerRadius: Theme.radiusSM))
                .shadow(color: Theme.shadow.opacity(0.14), radius: 2, y: 1)
            Text(L("Mac 解霸"))
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Applies window background color across appearance changes and configures merged hidden title bar chrome.
struct WindowChrome: View {
    let color: String
    var mergedTitleBar = false

    var body: some View {
        ChromeHost(color: color, mergedTitleBar: mergedTitleBar)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }

    private struct ChromeHost: NSViewRepresentable {
        let color: String
        let mergedTitleBar: Bool

        func makeNSView(context: Context) -> HostView {
            HostView(color: color, mergedTitleBar: mergedTitleBar)
        }

        func updateNSView(_ view: HostView, context: Context) {
            view.color = color
            view.mergedTitleBar = mergedTitleBar
            view.apply()
        }

        final class HostView: NSView {
            var color: String
            var mergedTitleBar: Bool

            init(color: String, mergedTitleBar: Bool) {
                self.color = color
                self.mergedTitleBar = mergedTitleBar
                super.init(frame: .zero)
            }

            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                apply()
            }

            override func viewDidChangeEffectiveAppearance() {
                super.viewDidChangeEffectiveAppearance()
                apply()
            }

            func apply() {
                guard let window else { return }
                window.backgroundColor = Theme.ns(color)
                guard mergedTitleBar else { return }
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.titlebarSeparatorStyle = .none
                window.isMovableByWindowBackground = true
            }
        }
    }
}

/// Three-layer soft ambient shadow used on cards, reading panes, and glass surfaces.
private struct ElevationShadow: ViewModifier {
    enum Level { case rest, raised, overlay }
    let level: Level
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let base = scheme == .dark ? Color.black : Theme.shadow
        switch (level, scheme) {
        case (.rest, .dark):
            content
                .shadow(color: base.opacity(0.32), radius: 2, y: 1)
                .shadow(color: base.opacity(0.28), radius: 10, y: 6)
        case (.rest, _):
            content
                .shadow(color: base.opacity(0.06), radius: 2, y: 1)
                .shadow(color: base.opacity(0.05), radius: 7, y: 4)
                .shadow(color: base.opacity(0.06), radius: 18, y: 10)
        case (.raised, .dark):
            content
                .shadow(color: base.opacity(0.40), radius: 3, y: 2)
                .shadow(color: base.opacity(0.38), radius: 16, y: 10)
        case (.raised, _):
            content
                .shadow(color: base.opacity(0.08), radius: 2, y: 2)
                .shadow(color: base.opacity(0.08), radius: 12, y: 8)
                .shadow(color: base.opacity(0.10), radius: 28, y: 16)
        case (.overlay, .dark):
            content
                .shadow(color: base.opacity(0.48), radius: 6, y: 4)
                .shadow(color: base.opacity(0.50), radius: 28, y: 18)
        case (.overlay, _):
            content
                .shadow(color: base.opacity(0.08), radius: 3, y: 2)
                .shadow(color: base.opacity(0.09), radius: 20, y: 14)
                .shadow(color: base.opacity(0.12), radius: 40, y: 24)
        }
    }
}

private struct PaneGround: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.radiusLG)
            .fill(Theme.dataSurface)
    }
}

extension View {
    /// Clean cold-white (Light) or cool obsidian (Dark) window canvas.
    func canvasWindow(mergedTitleBar: Bool = false) -> some View {
        lineSpacing(Theme.bodyLineSpacing)
            .background(Theme.canvas)
            .background(WindowChrome(color: "canvas", mergedTitleBar: mergedTitleBar))
    }

    /// Elevated surface for modal sheets and confirmation dialogs.
    func dialogSheet() -> some View {
        lineSpacing(Theme.dialogLineSpacing)
            .background(Theme.elevated)
            .background(WindowChrome(color: "elevated", mergedTitleBar: false))
    }

    /// Opaque high-scatter reading pane (LG-01) for inspector and dense data views.
    func pane() -> some View {
        background { PaneGround() }
            .clipShape(.rect(cornerRadius: Theme.radiusLG))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusLG).strokeBorder(Theme.line))
            .modifier(ElevationShadow(level: .rest))
    }

    /// Opaque card container with 1px subtle border and soft rest shadow.
    func card(radius: CGFloat = Theme.radiusMD) -> some View {
        background(Theme.dataSurface, in: .rect(cornerRadius: radius))
            .clipShape(.rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.line))
            .modifier(ElevationShadow(level: .rest))
    }

    /// Translucent Liquid Glass card with refractive rim, short top specular highlight, and raised shadow.
    func glassCard(radius: CGFloat = Theme.radiusLG, tint: Color? = nil) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius)
                .fill(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Theme.glassCardGradient))
                .glassEffect(.regular, in: .rect(cornerRadius: radius))
        }
        .overlay(alignment: .topLeading) {
            GeometryReader { proxy in
                Capsule()
                    .fill(Theme.specularHighlight)
                    .frame(width: min(proxy.size.width * 0.28, 180), height: 1)
                    .padding(.leading, radius)
                    .allowsHitTesting(false)
            }
        }
        .clipShape(.rect(cornerRadius: radius))
        .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.rimBorder))
        .modifier(ElevationShadow(level: .raised))
    }

    /// Footer action strip along the bottom edge of a modal dialog.
    func dialogFoot() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rule() }
    }

    /// Elevated capsule for transient activity progress over AppKit or SwiftUI views.
    func floatingCapsule() -> some View {
        background(Theme.elevated, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.rimBorder))
            .modifier(ElevationShadow(level: .overlay))
    }
}
