import AppKit
import SwiftUI

/// Visual KV v1.1 (Kangzhe Design 8.0 Liquid Glass) — v3 Native macOS 26 Craft.
///
/// Color values live in `design-tokens.json` and are generated into
/// `Assets.xcassets` by `Scripts/make_theme.py` with both Light and Dark
/// appearances. Swift code references semantic roles only.
///
/// Material separation (LG-01 / LG-02):
/// - Native Unified Toolbar controls, welcome/lock cards, task capsule, and
///   drop shield use true macOS 26 Liquid Glass with crisp refractive borders.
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
        "accentGradientStart", "accentGradientEnd", "textAccent", "textAccentHover", "inkOnRisk",
        "accentSoft", "accentLine", "focusRing", "rowHover", "rowSelected",
        "risk", "riskSoft", "riskLine",
        "high", "highSoft", "highLine",
        "warn", "warnSoft", "warnLine",
        "info", "infoSoft", "infoLine",
        "ok", "okSoft", "okLine",
        "shadow", "brandAnchor", "well",
    ]

    /// Colors intentionally kept identical across Light and Dark appearances.
    static let sameInBothLooks: Set<String> = ["brandAnchor", "inkOnAccent"]

    private static func color(_ name: String) -> Color { Color(name) }

    // MARK: Surfaces

    static let canvas = color("canvas")
    static let dataSurface = color("dataSurface")
    static let dataSubtle = color("dataSubtle")
    static let elevated = color("elevated")

    // MARK: Glass

    static let rimBorder = color("rimBorder")
    static let specularHighlight = color("specularHighlight")

    // MARK: Borders

    static let line = color("line")
    static let lineStrong = color("lineStrong")

    // MARK: Ink

    static let ink = color("ink")
    static let ink2 = color("ink2")
    static let ink3 = color("ink3")
    static let ink4 = color("ink4")

    // MARK: Interactive (Amber)

    static let accent = color("accent")
    static let accentGradientStart = color("accentGradientStart")
    static let accentGradientEnd = color("accentGradientEnd")
    static let textAccent = color("textAccent")
    static let textAccentHover = color("textAccentHover")
    static let inkOnRisk = color("inkOnRisk")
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

    static let well = color("well")

    // MARK: Typography (Modern Sans-Serif + Tabular Mono)

    static let hero = Font.system(size: 22, weight: .semibold)
    static let title = Font.system(size: 16, weight: .semibold)
    static let section = Font.system(size: 15, weight: .semibold)
    static let cardTitle = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13)
    static let caption = Font.system(size: 12)
    static let micro = Font.system(size: 11)

    // MARK: 4-Step Continuous Radius Scale & Chrome Measures

    static let radiusXS: CGFloat = 4
    static let radiusSM: CGFloat = 6
    static let radiusMD: CGFloat = 10
    static let radiusLG: CGFloat = 16

    static let toolbarControlHeight: CGFloat = 30
    static let formControlHeight: CGFloat = 34
    static let formControlRadius: CGFloat = 8
    static let tabStripHeight: CGFloat = 32
    static let statusBarHeight: CGFloat = 28
    static let buttonHeight: CGFloat = 30

    static let bodyLineSpacing: CGFloat = 2.5
    static let dialogLineSpacing: CGFloat = 4.0

    /// Named colors for AppKit views (NSTableView, NSWindow).
    static func ns(_ name: String) -> NSColor {
        NSColor(named: NSColor.Name(name)) ?? .labelColor
    }

    // MARK: Derived Accessibility Colors (Not stored in Assets.xcassets to keep 51-set KV mirror exact)

    private static func dynamicNS(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: alpha
            )
        }
    }

    static let disabledFillNS = dynamicNS(light: 0xEFF1F5, dark: 0x222733)
    static let disabledFill = Color(nsColor: disabledFillNS)
    static let disabledInkNS = dynamicNS(light: 0x64676B, dark: 0xA0A8B6)
    static let disabledInk = Color(nsColor: disabledInkNS)
    static let disabledBorderNS = dynamicNS(light: 0xD4DAE3, dark: 0x323947)
    static let disabledBorder = Color(nsColor: disabledBorderNS)
    static let checkboxBorderNS = dynamicNS(light: 0x7E8794, dark: 0x646F82)
    static let checkboxBorder = Color(nsColor: checkboxBorderNS)
    static let accentTextOnSubtleNS = dynamicNS(light: 0x92400E, dark: 0xFBBF24)
    static let accentTextOnSubtle = Color(nsColor: accentTextOnSubtleNS)
}

/// Plain button style without AppKit/SwiftUI automatic disabled opacity dimming.
struct FlatNoDimButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Form & Dialog Buttons (Unified 34pt / 8pt Continuous, GEOM-01)

/// Primary filled action button: Kangzhe luminous amber gradient with dark ink (#0F1115, AAA).
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.formControlRadius, style: .continuous)
        let topColor: Color = configuration.isPressed
            ? Theme.accentActive
            : (hovering
                ? (scheme == .dark ? Theme.accentHover : Theme.accentGradientStart.mix(with: Theme.accentHover, by: 0.25))
                : Theme.accentGradientStart)
        let bottomColor: Color = configuration.isPressed
            ? Theme.accentActive
            : (hovering
                ? (scheme == .dark ? Theme.accent.mix(with: Theme.accentHover, by: 0.35) : Theme.accentHover)
                : Theme.accentGradientEnd)

        let fg: Color = isEnabled ? Theme.inkOnAccent : Theme.disabledInk

        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(height: Theme.formControlHeight)
            .background {
                if isEnabled {
                    shape
                        .fill(LinearGradient(colors: [topColor, bottomColor], startPoint: .top, endPoint: .bottom))
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [Theme.specularHighlight.opacity(scheme == .dark ? 0.42 : 0.48), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.5
                            )
                        }
                } else {
                    shape
                        .fill(Theme.disabledFill)
                        .overlay {
                            shape.strokeBorder(Theme.disabledBorder, lineWidth: 1)
                        }
                }
            }
            .shadow(
                color: isEnabled ? Theme.accent.opacity(scheme == .dark ? (hovering ? 0.32 : 0.18) : (hovering ? 0.26 : 0.14)) : .clear,
                radius: hovering ? 6 : 2,
                y: hovering ? 3 : 1
            )
            .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1)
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
        let shape = RoundedRectangle(cornerRadius: Theme.formControlRadius, style: .continuous)
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(isEnabled ? Theme.inkOnRisk : Theme.disabledInk)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 14)
            .frame(height: Theme.formControlHeight)
            .background {
                if isEnabled {
                    shape
                        .fill(Theme.risk)
                        .brightness(configuration.isPressed ? -0.06 : (hovering ? 0.04 : 0))
                        .overlay {
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: [Theme.specularHighlight.opacity(scheme == .dark ? 0.34 : 0.28), .clear],
                                    startPoint: .top,
                                    endPoint: .center
                                ),
                                lineWidth: 0.5
                            )
                        }
                } else {
                    shape
                        .fill(Theme.disabledFill)
                        .overlay {
                            shape.strokeBorder(Theme.disabledBorder, lineWidth: 1)
                        }
                }
            }
            .shadow(color: isEnabled ? Theme.risk.opacity(hovering ? 0.28 : 0.14) : .clear, radius: hovering ? 6 : 2, y: hovering ? 3 : 1)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// Secondary outlined button with monotonic Dark elevation and unified 34pt / 8pt continuous geometry.
struct SecondaryButtonStyle: ButtonStyle {
    var small = false
    var on = false
    var danger = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let radius = small ? Theme.radiusSM : Theme.formControlRadius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let restFill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        let hoverFill = scheme == .dark ? Theme.elevated : Theme.dataSubtle
        let fill: Color = isEnabled
            ? (on ? Theme.accentSoft : (danger && hovering ? Theme.riskSoft : (hovering ? hoverFill : restFill)))
            : Theme.disabledFill
        let border: Color = isEnabled
            ? (on ? Theme.accentLine : (danger ? Theme.riskLine : (hovering ? Theme.lineStrong : Theme.line)))
            : Theme.disabledBorder
        let fg: Color = isEnabled
            ? (danger ? Theme.risk : (on ? Theme.accentTextOnSubtle : Theme.ink))
            : Theme.disabledInk

        configuration.label
            .font(small ? Theme.caption.weight(.medium) : Theme.body.weight(.medium))
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, small ? 10 : 13)
            .frame(height: small ? 24 : Theme.formControlHeight)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .scaleEffect(configuration.isPressed && isEnabled ? 0.985 : 1)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

// MARK: - Unified 30pt Native Toolbar Liquid Glass Controls (All Capsule)

/// True Liquid Glass capsule shell for grouped Unified Toolbar controls.
struct ToolbarGlassCapsule: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .frame(height: Theme.toolbarControlHeight)
            .background {
                Capsule()
                    .fill(scheme == .dark ? Theme.elevated.opacity(0.32) : Theme.dataSurface.opacity(0.55))
                    .glassEffect(.regular, in: .capsule)
            }
            .overlay {
                Capsule()
                    .strokeBorder(
                        scheme == .dark ? Theme.rimBorder : Theme.line.opacity(0.92),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func toolbarGlassCapsule() -> some View {
        modifier(ToolbarGlassCapsule())
    }
}

/// Compact capsule icon button placed inside a `30pt` toolbar glass group.
struct ToolbarIconButtonStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let fg: Color = isEnabled
            ? (on ? Theme.accentTextOnSubtle : (hovering ? Theme.ink : Theme.ink2))
            : Theme.disabledInk
        let bg: Color = isEnabled
            ? (on ? Theme.accentSoft : (hovering ? Theme.rowHover : .clear))
            : .clear
        let stroke: Color = isEnabled && on ? Theme.accentLine.opacity(0.85) : .clear

        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(fg)
            .frame(minWidth: 28, minHeight: 24)
            .frame(height: 24)
            .background(bg, in: .capsule)
            .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.5))
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.94 : 1)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Standalone `30×30pt` circular Liquid Glass icon button for Unified Toolbar.
struct ToolbarCircleIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color = isEnabled
            ? (hovering
                ? (scheme == .dark ? Theme.elevated.opacity(0.55) : Theme.dataSurface.opacity(0.82))
                : (scheme == .dark ? Theme.elevated.opacity(0.32) : Theme.dataSurface.opacity(0.55)))
            : Theme.disabledFill.opacity(0.85)
        let border: Color = isEnabled
            ? (scheme == .dark ? Theme.rimBorder : Theme.line.opacity(0.92))
            : Theme.disabledBorder

        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isEnabled ? (hovering ? Theme.ink : Theme.ink2) : Theme.disabledInk)
            .frame(width: Theme.toolbarControlHeight, height: Theme.toolbarControlHeight)
            .background {
                Capsule()
                    .fill(bg)
                    .glassEffect(.regular, in: .capsule)
            }
            .overlay {
                Capsule().strokeBorder(border, lineWidth: 0.5)
            }
            .contentShape(.circle)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.95 : 1)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Standalone `30pt` glass capsule button for toolbar text actions.
struct ToolbarCapsuleButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color = isEnabled
            ? (hovering
                ? (scheme == .dark ? Theme.elevated.opacity(0.55) : Theme.dataSurface.opacity(0.82))
                : (scheme == .dark ? Theme.elevated.opacity(0.32) : Theme.dataSurface.opacity(0.55)))
            : Theme.disabledFill.opacity(0.85)
        let border: Color = isEnabled
            ? (scheme == .dark ? Theme.rimBorder : Theme.line.opacity(0.92))
            : Theme.disabledBorder

        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isEnabled ? (hovering ? Theme.ink : Theme.ink2) : Theme.disabledInk)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .frame(height: Theme.toolbarControlHeight)
            .background {
                Capsule()
                    .fill(bg)
                    .glassEffect(.regular, in: .capsule)
            }
            .overlay {
                Capsule().strokeBorder(border, lineWidth: 0.5)
            }
            .contentShape(.capsule)
            .scaleEffect(configuration.isPressed && isEnabled ? 0.97 : 1)
            .onHover { hovering = $0 && isEnabled }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

/// `30pt` Liquid Glass capsule segmented control for Unified Toolbar.
/// Full-capsule hit-testing: outer padding sits inside each segment Button label with rectangular contentShape so 2pt inner-edge clicks never miss.
struct ToolbarSegmented<Choice: Hashable, Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var selection: Choice
    let choices: [Choice]
    let name: (Choice) -> String
    var anchorID: ((Choice) -> String)? = nil
    @ViewBuilder let label: (Choice) -> Label

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                Segment(
                    chosen: choice == selection,
                    name: name(choice),
                    anchorID: anchorID?(choice),
                    leadingPadding: index == 0 ? 3 : 1,
                    trailingPadding: index == choices.count - 1 ? 3 : 1
                ) {
                    selection = choice
                } label: {
                    label(choice)
                }
            }
        }
        .toolbarGlassCapsule()
        .overlay {
            if !isEnabled {
                Capsule()
                    .strokeBorder(Theme.disabledBorder, lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private struct Segment<SegmentLabel: View>: View {
        let chosen: Bool
        let name: String
        let anchorID: String?
        let leadingPadding: CGFloat
        let trailingPadding: CGFloat
        let choose: () -> Void
        @ViewBuilder let label: () -> SegmentLabel
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            let fg: Color = isEnabled
                ? (chosen ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                : Theme.disabledInk
            let bg: Color = isEnabled
                ? (chosen ? Theme.elevated : (hovering ? Theme.rowHover : .clear))
                : (chosen ? Theme.disabledFill : .clear)
            let border: Color = !isEnabled && chosen ? Theme.disabledBorder : .clear
            let shadowColor: Color = isEnabled && chosen
                ? (scheme == .dark ? Color.black.opacity(0.38) : Theme.ink.opacity(0.08))
                : .clear

            Button(action: choose) {
                label()
                    .foregroundStyle(fg)
                    .frame(minWidth: 28)
                    .frame(height: 24)
                    .background(bg, in: .capsule)
                    .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
                    .shadow(
                        color: shadowColor,
                        radius: scheme == .dark ? 3 : 1.5,
                        y: 1
                    )
                    .padding(.leading, leadingPadding)
                    .padding(.trailing, trailingPadding)
                    .padding(.vertical, 3)
                    .contentShape(.rect)
            }
            .buttonStyle(FlatNoDimButtonStyle())
            .contentShape(.rect)
            .background {
                if let anchorID {
                    ToolbarFrameAnchor(id: anchorID)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 && isEnabled }
            .help(name)
            .accessibilityLabel(name)
            .modifier(OptionalAccessibilityIdentifier(id: anchorID))
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }
}

/// Compact pill-shaped segmented control used inside Inspector, Settings, and Queue.
/// Full-capsule hit-testing: frame, padding, background, and contentShape live inside the Button label.
struct Segmented<Choice: Hashable, Label: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var selection: Choice
    let choices: [Choice]
    let name: (Choice) -> String
    var height: CGFloat = 26
    var anchorID: ((Choice) -> String)? = nil
    @ViewBuilder let label: (Choice) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { choice in
                Segment(chosen: choice == selection, height: height, name: name(choice), anchorID: anchorID?(choice)) {
                    selection = choice
                } label: {
                    label(choice)
                }
            }
        }
        .font(Theme.caption.weight(.medium))
        .padding(2)
        .frame(height: height)
        .background(isEnabled ? Theme.dataSubtle : Theme.disabledFill, in: .capsule)
        .overlay(Capsule().strokeBorder(isEnabled ? Theme.line : Theme.disabledBorder, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
    }

    private struct Segment<SegmentLabel: View>: View {
        let chosen: Bool
        let height: CGFloat
        let name: String
        let anchorID: String?
        let choose: () -> Void
        @ViewBuilder let label: () -> SegmentLabel
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorScheme) private var scheme
        @State private var hovering = false

        var body: some View {
            let fg: Color = isEnabled
                ? (chosen ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                : Theme.disabledInk
            let selectedDisabledFill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
            let bg: Color = isEnabled
                ? (chosen ? Theme.elevated : (hovering ? Theme.rowHover : .clear))
                : (chosen ? selectedDisabledFill : .clear)
            let border: Color = !isEnabled && chosen ? Theme.disabledBorder : .clear
            let shadowColor: Color = isEnabled && chosen
                ? (scheme == .dark ? Color.black.opacity(0.32) : Theme.ink.opacity(0.08))
                : .clear

            Button(action: choose) {
                label()
                    .foregroundStyle(fg)
                    .padding(.horizontal, 12)
                    .frame(height: max(18, height - 4))
                    .background(bg, in: .capsule)
                    .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
                    .shadow(
                        color: shadowColor,
                        radius: scheme == .dark ? 2 : 1,
                        y: 0.5
                    )
                    .contentShape(.capsule)
            }
            .buttonStyle(FlatNoDimButtonStyle())
            .contentShape(.capsule)
            .background {
                if let anchorID {
                    ToolbarFrameAnchor(id: anchorID)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovering = $0 && isEnabled }
            .help(name)
            .accessibilityLabel(name)
            .modifier(OptionalAccessibilityIdentifier(id: anchorID))
            .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }
}

/// Small semantic status badge using the 4pt (`radiusXS`) continuous radius.
struct Badge: View {
    enum Tone {
        case plain, accent, ok, high, warn, risk, info

        var colors: (ink: Color, ground: Color, border: Color) {
            switch self {
            case .plain: (Theme.ink2, Theme.dataSubtle, Theme.line)
            case .accent: (Theme.accentTextOnSubtle, Theme.accentSoft, Theme.accentLine)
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
        let shape = RoundedRectangle(cornerRadius: Theme.radiusXS, style: .continuous)
        Text(text)
            .font(Theme.micro.weight(.medium))
            .foregroundStyle(tone.colors.ink)
            .padding(.horizontal, 6)
            .frame(height: 18)
            .background(tone.colors.ground, in: shape)
            .overlay(shape.strokeBorder(tone.colors.border, lineWidth: 0.75))
    }
}

/// Selectable chip button for default-app format chips.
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
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.75))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// Text input wrapper with KV v1.1 focus ring and unified 34pt / 8pt continuous radius.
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

/// Styled chrome around a SwiftUI or AppKit text input control (matches 34pt / 8pt buttons & dropdowns).
struct FieldChrome<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let fill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        let shape = RoundedRectangle(cornerRadius: Theme.formControlRadius, style: .continuous)
        let ringShape = RoundedRectangle(cornerRadius: Theme.formControlRadius + 2.5, style: .continuous)
        content()
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 10)
            .frame(height: Theme.formControlHeight)
            .background(fill, in: shape)
            .overlay(
                shape.strokeBorder(focused ? Theme.accent : (hovering ? Theme.lineStrong : Theme.line), lineWidth: 1)
            )
            .padding(2.5)
            .background(focused ? AnyShapeStyle(Theme.focusRing) : AnyShapeStyle(.clear), in: ringShape)
            .padding(-2.5)
            .onHover { hovering = $0 }
    }
}

/// Square checkbox with luminous amber fill and dark ink checkmark.
struct CheckboxStyle: ToggleStyle {
    var showsLabel = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let offFill = scheme == .dark ? Theme.dataSubtle : Theme.dataSurface
        let shape = RoundedRectangle(cornerRadius: Theme.radiusXS, style: .continuous)
        let boxFill: Color = isEnabled ? (configuration.isOn ? Theme.accent : offFill) : Theme.disabledFill
        let boxBorder: Color = isEnabled ? (configuration.isOn ? Theme.accent : Theme.checkboxBorder) : Theme.disabledBorder
        let markColor: Color = configuration.isOn ? (isEnabled ? Theme.inkOnAccent : Theme.disabledInk) : .clear

        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(markColor)
                    .frame(width: 16, height: 16)
                    .background(boxFill, in: shape)
                    .overlay(
                        shape.strokeBorder(boxBorder, lineWidth: 1)
                    )
                if showsLabel {
                    configuration.label
                        .foregroundStyle(isEnabled ? Theme.ink2 : Theme.disabledInk)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(FlatNoDimButtonStyle())
    }
}

/// Custom dropdown menu aligned to the unified 34pt / 8pt continuous geometry.
struct DropDown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    var anchorID: String? = nil
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.formControlRadius, style: .continuous)
        let fill: Color = isEnabled
            ? (scheme == .dark
                ? (hovering ? Theme.elevated : Theme.dataSubtle)
                : (hovering ? Theme.dataSubtle : Theme.dataSurface))
            : Theme.disabledFill
        let border: Color = isEnabled ? (hovering ? Theme.lineStrong : Theme.line) : Theme.disabledBorder
        let fg: Color = isEnabled ? Theme.ink : Theme.disabledInk
        let chevronColor: Color = isEnabled ? Theme.ink3 : Theme.disabledInk
        let currentTitle = title(selection)

        let labelView = HStack(spacing: 6) {
            Text(currentTitle)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(chevronColor)
        }
        .font(Theme.body)
        .foregroundStyle(fg)
        .padding(.horizontal, 11)
        .frame(height: Theme.formControlHeight)
        .background(fill, in: shape)
        .overlay(shape.strokeBorder(border, lineWidth: 1))
        .contentShape(shape)

        Group {
            if isEnabled {
                Menu {
                    ForEach(options, id: \.self) { value in
                        Toggle(
                            title(value),
                            isOn: Binding(
                                get: { value == selection },
                                set: { isOn in
                                    if isOn { selection = value }
                                }
                            )
                        )
                    }
                } label: {
                    labelView
                }
                .id(currentTitle)
                .menuStyle(.button)
                .buttonStyle(.plain)
            } else {
                labelView
            }
        }
        .background {
            if let anchorID {
                ToolbarFrameAnchor(id: anchorID, value: currentTitle)
            }
        }
        .fixedSize()
        .onHover { hovering = $0 && isEnabled }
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

/// Thin progress bar using `well` track and luminous amber fill.
struct Meter: View {
    let value: Double
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { frame in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                Capsule().fill(Theme.accent).frame(width: max(value > 0 ? height : 0, frame.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: height)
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

/// Compact app mark for the Welcome toolbar.
struct Brand: View {
    var body: some View {
        HStack(spacing: 7) {
            Image(nsImage: Icons.appIcon)
                .resizable()
                .frame(width: 20, height: 20)
                .clipShape(.rect(cornerRadius: 5, style: .continuous))
                .shadow(color: Theme.ink.opacity(0.10), radius: 1.5, y: 0.5)
            Text(L("Mac 解霸"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
        }
        .padding(.horizontal, 4)
        .frame(height: Theme.toolbarControlHeight)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Applies window background color across appearance changes and configures native macOS 26 Unified Toolbar.
struct WindowChrome: View {
    let color: String
    var unifiedToolbar = false

    var body: some View {
        ChromeHost(color: color, unifiedToolbar: unifiedToolbar)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }

    private struct ChromeHost: NSViewRepresentable {
        let color: String
        let unifiedToolbar: Bool

        func makeNSView(context: Context) -> HostView {
            HostView(color: color, unifiedToolbar: unifiedToolbar)
        }

        func updateNSView(_ view: HostView, context: Context) {
            view.color = color
            view.unifiedToolbar = unifiedToolbar
            view.apply()
        }

        final class HostView: NSView {
            var color: String
            var unifiedToolbar: Bool

            init(color: String, unifiedToolbar: Bool) {
                self.color = color
                self.unifiedToolbar = unifiedToolbar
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
                window.contentView?.needsDisplay = true
                guard unifiedToolbar else { return }
                window.toolbarStyle = .unified
                window.titleVisibility = .hidden
                window.titlebarSeparatorStyle = .none
                window.titlebarAppearsTransparent = false
                window.isMovableByWindowBackground = false
            }
        }
    }
}

/// Cool-neutral soft ambient shadows on Light; deep obsidian elevation shadows on Dark.
private struct ElevationShadow: ViewModifier {
    enum Level { case rest, raised, overlay }
    let level: Level
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let base = scheme == .dark ? Color.black : Theme.ink
        switch (level, scheme) {
        case (.rest, .dark):
            content
                .shadow(color: base.opacity(0.32), radius: 2, y: 1)
                .shadow(color: base.opacity(0.26), radius: 10, y: 6)
        case (.rest, _):
            content
                .shadow(color: base.opacity(0.04), radius: 1.5, y: 1)
                .shadow(color: base.opacity(0.04), radius: 8, y: 4)
        case (.raised, .dark):
            content
                .shadow(color: base.opacity(0.38), radius: 3, y: 2)
                .shadow(color: base.opacity(0.34), radius: 16, y: 10)
        case (.raised, _):
            content
                .shadow(color: base.opacity(0.05), radius: 3, y: 1)
                .shadow(color: base.opacity(0.06), radius: 16, y: 8)
        case (.overlay, .dark):
            content
                .shadow(color: base.opacity(0.46), radius: 6, y: 4)
                .shadow(color: base.opacity(0.48), radius: 24, y: 14)
        case (.overlay, _):
            content
                .shadow(color: base.opacity(0.07), radius: 4, y: 2)
                .shadow(color: base.opacity(0.09), radius: 20, y: 10)
        }
    }
}

private extension Color {
    func mix(with other: Color, by fraction: Double) -> Color {
        self.mix(with: other, by: fraction, in: .perceptual)
    }
}

extension View {
    /// Clean cold-white (Light) or cool obsidian (Dark) window canvas.
    func canvasWindow(unifiedToolbar: Bool = false) -> some View {
        lineSpacing(Theme.bodyLineSpacing)
            .background(Theme.canvas)
            .background(WindowChrome(color: "canvas", unifiedToolbar: unifiedToolbar))
    }

    /// Elevated surface for modal sheets and confirmation dialogs.
    func dialogSheet() -> some View {
        lineSpacing(Theme.dialogLineSpacing)
            .background(Theme.elevated)
            .background(WindowChrome(color: "elevated", unifiedToolbar: false))
    }

    /// Opaque card container with 1px subtle border and soft rest shadow.
    func card(radius: CGFloat = Theme.radiusMD) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Theme.dataSurface, in: shape)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
            .modifier(ElevationShadow(level: .rest))
    }

    /// Cool translucent Liquid Glass card (zero warm beige tint on Light).
    func glassCard(radius: CGFloat = Theme.radiusLG, tint: Color? = nil) -> some View {
        CoolGlassCard(radius: radius, tint: tint, elevation: .raised) { self }
    }

    /// Floating Liquid Glass surface for task capsule, drop shield card, and toasts.
    func floatingGlassSurface(radius: CGFloat = Theme.radiusLG, tint: Color? = nil, border: Color? = nil) -> some View {
        CoolGlassCard(radius: radius, tint: tint, border: border, elevation: .overlay) { self }
    }

    /// Footer action strip along the bottom edge of a modal dialog.
    func dialogFoot() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rule() }
    }
}

private struct CoolGlassCard<Content: View>: View {
    let radius: CGFloat
    var tint: Color? = nil
    var border: Color? = nil
    let elevation: ElevationShadow.Level
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let veil: Color = tint ?? (scheme == .dark ? Theme.elevated.opacity(0.50) : Theme.dataSurface.opacity(0.72))
        let strokeColor: Color = border ?? (scheme == .dark ? Theme.rimBorder : Theme.line.opacity(0.95))

        content()
            .background {
                shape
                    .fill(veil)
                    .glassEffect(.regular, in: shape)
            }
            .overlay {
                shape
                    .strokeBorder(strokeColor, lineWidth: scheme == .dark ? 0.75 : 1)
                    .allowsHitTesting(false)
            }
            .overlay {
                if scheme == .dark {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Theme.specularHighlight.opacity(0.28), .clear],
                                startPoint: .top,
                                endPoint: .center
                            ),
                            lineWidth: 0.5
                        )
                        .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .modifier(ElevationShadow(level: elevation))
    }
}
