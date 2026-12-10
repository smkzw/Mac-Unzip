import AppKit
import SwiftUI

/// The look of the family of apps this is one of, named by meaning: a paper
/// background, white surfaces on it, one warm gray for text from dark to
/// faint, and a single amber accent. The values are not here. They are the
/// family's design tokens, and `Scripts/make_theme.py` writes them into the
/// asset catalog as colour sets with a light and a dark look, so the app
/// follows the system's appearance by itself.
///
/// The controls below are the family's, each with the measures of its
/// stylesheet: a bar of the surface across the window, buttons 30 high with
/// corners of 8, a list on the second surface in a card whose chosen rows are
/// the surface with the accent for a bookmark at their left, panels of the
/// surface edged with a line, and one way of saying "selected" for each kind
/// of thing.
enum Theme {
    /// Every colour by its name in the catalog. The tests go through them.
    static let names = [
        "paper", "paper2", "surface", "surface2", "surface3", "line", "lineStrong",
        "ink", "ink2", "ink3", "ink4", "accent", "accentSoft", "accentLine", "accentFillTop", "accentFillBottom",
        "ok", "okSoft", "warn", "warnSoft", "warnLine", "risk", "riskSoft", "riskLine", "info", "infoSoft", "infoLine",
        "inkOnAccent", "shadow", "wash", "focus", "focusRing", "well",
    ]

    /// The three that do not change with the appearance: what is read on the
    /// amber is dark in the dark too, a shade is a shade, and so is the wash.
    static let sameInBothLooks: Set<String> = ["inkOnAccent", "shadow", "wash"]

    private static func color(_ name: String) -> Color { Color(name) }

    /// The window.
    static let paper = color("paper")
    /// A well something sits in: a track of segments, a field of its own.
    static let paper2 = color("paper2")
    /// A card, a dialog, the bar across the window, what floats over the content.
    static let surface = color("surface")
    /// The ground of a list, a note, a control under the pointer.
    static let surface2 = color("surface2")
    /// A row or a chip under the pointer, a plain tag.
    static let surface3 = color("surface3")
    /// The edge of a surface, and the stronger one where it has to be found.
    static let line = color("line")
    static let lineStrong = color("lineStrong")
    /// Text: the main, the body, the secondary, the faint.
    static let ink = color("ink")
    static let ink2 = color("ink2")
    static let ink3 = color("ink3")
    static let ink4 = color("ink4")
    /// The one accent: the action to take, and what is selected.
    static let accent = color("accent")
    static let accentSoft = color("accentSoft")
    static let accentLine = color("accentLine")
    /// What is read on the accent's fill: the same in both looks.
    static let inkOnAccent = color("inkOnAccent")
    /// What went right, what to look at, what went wrong.
    static let ok = color("ok")
    static let warn = color("warn")
    static let risk = color("risk")
    static let info = color("info")
    static let okSoft = color("okSoft")
    static let warnSoft = color("warnSoft")
    static let riskSoft = color("riskSoft")
    static let riskLine = color("riskLine")
    static let infoSoft = color("infoSoft")
    /// The edge of a field that has the keyboard's attention, and the soft
    /// ring of the accent around it.
    static let focus = color("focus")
    static let focusRing = color("focusRing")
    /// The empty track of a progress meter.
    static let well = color("well")
    /// What floats over the content is shaded with, and the wash of the
    /// accent at the top left of a window.
    static let shadow = color("shadow")
    static let wash = color("wash")

    /// What the main action of a dialog is filled with.
    static let accentFill = LinearGradient(colors: [color("accentFillTop"), color("accentFillBottom")], startPoint: .top, endPoint: .bottom)

    // MARK: Type

    /// The title of a dialog.
    static let title = Font.system(size: 15, weight: .semibold)
    /// The title of a card, of a section of a form.
    static let cardTitle = Font.system(size: 14, weight: .semibold)
    /// What there is to read.
    static let body = Font.system(size: 13)
    /// A note beside it, in the third ink.
    static let caption = Font.system(size: 12)
    /// The heading of a screen with nothing to show, in the serif: each app
    /// of the family writes its headings in it.
    static let display = Font.system(size: 24, weight: .semibold, design: .serif)
    /// The greeting a screen opens with, in the serif, and the name of the
    /// screen of the settings.
    static let hero = Font.system(size: 22, weight: .semibold, design: .serif)
    /// The name of the one thing a panel is about, in the serif.
    static let detailTitle = Font.system(size: 21, weight: .semibold, design: .serif)

    // MARK: Measures

    /// The corners of a card, and of a control.
    static let cardRadius: CGFloat = 10
    /// The corners of a panel: a list pane, the panel at the side of a window.
    static let paneRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
    /// The bar across the top of the window, and a button.
    static let barHeight: CGFloat = 52
    static let buttonHeight: CGFloat = 30
    /// What a line of text leaves under it, so that a paragraph has the
    /// family's line height. The stylesheet gives the body of a window 1.45
    /// and a dialog 1.6; the system font's own line is lower, and that of the
    /// Chinese glyphs beside it is not what a line is made of.
    static let bodyLineSpacing: CGFloat = 3.5
    static let dialogLineSpacing: CGFloat = 5.5

    /// The same colors for AppKit, which draws the list and the windows.
    static func ns(_ name: String) -> NSColor {
        NSColor(named: NSColor.Name(name)) ?? .labelColor
    }
}

/// The main action of a dialog: filled with the accent's gradient and titled
/// in the ink, the way the family's other apps draw theirs. A hairline of
/// light along the top edge and nowhere else, the accent's own shade under
/// it; under the pointer the fill is a little lighter and the shade deeper.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    /// The shade under the button is the stylesheet's own number, the light
    /// accent at its opacity: the same in the dark look.
    private static let shade = Color(red: 180 / 255, green: 83 / 255, blue: 10 / 255)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.inkOnAccent)
            // A button's name is one line, whatever the room: a narrow window gives the tabs less instead.
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .frame(minHeight: Theme.buttonHeight)
            .background { Fill(lighter: hovering) }
            .shadow(color: Self.shade.opacity(hovering ? 0.5 : 0.30), radius: hovering ? 5 : 1, y: hovering ? 3 : 1)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 && isEnabled }
    }

    /// The fill, with the hairline of light along its top edge: a strip cut
    /// to the shape, so that the sides and the bottom keep the fill alone.
    private struct Fill: View {
        let lighter: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Theme.controlRadius)
            shape
                .fill(Theme.accentFill)
                .brightness(lighter ? 0.05 : 0)
                .overlay(alignment: .top) {
                    Rectangle().fill(.white.opacity(lighter ? 0.4 : 0.35)).frame(height: 1)
                }
                .clipShape(shape)
        }
    }
}

/// Any other button: the surface, edged, titled in the ink. `small` is the
/// one beside a row of a form, 24 high.
struct SecondaryButtonStyle: ButtonStyle {
    var small = false
    /// Drawn as taken: the accent, softly, as a filter that is on.
    var on = false
    /// What cannot be taken back: named in the color of what went wrong.
    var danger = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(small ? Theme.caption.weight(.medium) : Theme.body.weight(.medium))
            .foregroundStyle(danger ? Theme.risk : (on ? Theme.accent : Theme.ink))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, small ? 9 : 12)
            .frame(minHeight: small ? 24 : Theme.buttonHeight)
            .background(
                on ? Theme.accentSoft : (danger && hovering ? Theme.riskSoft : (hovering ? Theme.surface2 : Theme.surface)),
                in: .rect(cornerRadius: small ? 6 : Theme.controlRadius)
            )
            .overlay(
                RoundedRectangle(cornerRadius: small ? 6 : Theme.controlRadius)
                    .strokeBorder(on ? Theme.accentLine : (danger ? Theme.riskLine : (hovering ? Theme.ink4 : Theme.lineStrong)))
            )
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// An icon alone in a bar, 32 by 32, in the second ink; under the pointer the
/// ground of the bar darkens a step. `on` is a state that stays while the
/// button is not pressed, a pane shown: the accent on its soft ground.
struct IconButtonStyle: ButtonStyle {
    var on = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14))
            .foregroundStyle(on ? Theme.accent : (hovering ? Theme.ink : Theme.ink2))
            .frame(width: 32, height: 32)
            .background(on ? Theme.accentSoft : (hovering ? Theme.surface3 : .clear), in: .rect(cornerRadius: Theme.controlRadius))
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .onHover { hovering = $0 }
    }
}

/// One of a few, side by side: a track of the second paper, the one chosen a
/// segment of the surface with the ink on it. This is how the family says
/// "selected" of a control; a row and a chip say it with the accent.
struct Segmented<Choice: Hashable, Label: View>: View {
    @Binding var selection: Choice
    let choices: [Choice]
    /// What is read for it, for the window's own list of what is on screen.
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
        .background(Theme.paper2, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
    }

    private struct Segment<SegmentLabel: View>: View {
        let chosen: Bool
        let name: String
        let choose: () -> Void
        @ViewBuilder let label: () -> SegmentLabel
        @State private var hovering = false

        var body: some View {
            Button(action: choose) { label() }
                .buttonStyle(.plain)
                .foregroundStyle(chosen ? Theme.ink : (hovering ? Theme.ink : Theme.ink2))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(chosen ? Theme.surface : .clear, in: .rect(cornerRadius: 7))
                .shadow(color: chosen ? Theme.shadow.opacity(0.12) : .clear, radius: 1, y: 1)
                .onHover { hovering = $0 }
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(chosen ? .isSelected : [])
        }
    }
}

/// A word in a round-ended lozenge: the format of what is open, a count. Quiet, unless it is the accent's.
struct Pill: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(Theme.caption)
            .foregroundStyle(accent ? Theme.accent : Theme.ink3)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(accent ? Theme.accentSoft : Theme.surface2, in: .capsule)
            .overlay(Capsule().strokeBorder(accent ? Theme.accentLine : Theme.line))
    }
}

/// A small label of a state: encrypted, unsafe, a name's encoding repaired.
struct Badge: View {
    enum Tone {
        case plain, accent, ok, warn, risk, info

        /// What it says, and what it says it on.
        var colors: (ink: Color, ground: Color) {
            switch self {
            case .plain: (Theme.ink2, Theme.surface3)
            case .accent: (Theme.accent, Theme.accentSoft)
            case .ok: (Theme.ok, Theme.okSoft)
            case .warn: (Theme.warn, Theme.warnSoft)
            case .risk: (Theme.risk, Theme.riskSoft)
            case .info: (Theme.info, Theme.infoSoft)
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
            .font(Theme.caption)
            .foregroundStyle(tone.colors.ink)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(tone.colors.ground, in: .rect(cornerRadius: 5))
    }
}

/// Something to pick from a row of them: a round-ended lozenge with an edge,
/// 26 high, as the recent archives on the welcome screen are.
struct ChipButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.caption)
            .foregroundStyle(hovering ? Theme.ink : Theme.ink2)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(Theme.surface, in: .capsule)
            .overlay(Capsule().strokeBorder(hovering ? Theme.ink4 : Theme.lineStrong))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .onHover { hovering = $0 }
    }
}

/// A place to type: the surface, edged, 30 high. With the keyboard's attention
/// its edge is the accent's line, with the accent's soft ring around it.
struct FamilyField<Content: View>: View {
    /// The field the keyboard starts in, as the password of a locked archive is.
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

/// The edge of a field and the ring around it, around whatever takes the
/// keyboard's attention inside it. `focused` says whether it has it: an AppKit
/// field of our own reports it, as it is not asked by the one above.
struct FieldChrome<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        content()
            .textFieldStyle(.plain)
            .font(Theme.body)
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(Theme.surface, in: .rect(cornerRadius: Theme.controlRadius))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.controlRadius)
                    .strokeBorder(focused ? Theme.focus : (hovering ? Theme.ink4 : Theme.lineStrong))
            )
            // The ring is drawn outside the field, and the field keeps its size.
            .padding(3)
            .background(focused ? AnyShapeStyle(Theme.focusRing) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Theme.controlRadius + 3))
            .padding(-3)
            .onHover { hovering = $0 }
    }
}

/// A tick box: a small square of the surface, edged, that takes the accent and
/// a white tick when it is on. The system's own is drawn the system's own way,
/// which on this macOS is a switch.
struct CheckboxStyle: ToggleStyle {
    /// Whether the name of what is set stands beside it. A form's line has the name at its left, so there it does not.
    var showsLabel = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(configuration.isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surface), in: .rect(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(configuration.isOn ? Theme.accent : Theme.lineStrong, lineWidth: 1))
                if showsLabel { configuration.label }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// The family's choice from a list: what is chosen, in the edge of a field,
/// with the mark that says there is a list. The system's own pop-up button is
/// drawn in the system's own greys, which are not the family's.
struct DropDown<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [Value]
    let title: (Value) -> String
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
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
            .frame(height: 30)
            .background(Theme.surface, in: .rect(cornerRadius: Theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.lineStrong))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.5)
    }
}

/// One after another, as many as fit on a line: chips, a row of tags.
struct Flow: Layout {
    var spacing: CGFloat = 8
    /// Whether each line stands in the middle of the room, as the chips under a heading do.
    var centred = false
    /// The widest an item is asked for, whatever its name.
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

/// How far along something is: a line four high, the accent on the empty track.
struct Meter: View {
    let value: Double

    var body: some View {
        GeometryReader { frame in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.well)
                Capsule().fill(Theme.accent).frame(width: max(4, frame.size.width * value))
            }
        }
        .frame(height: 4)
    }
}

/// A line of the family's between two things: the bars and the rows of the
/// window are drawn in its colours, not the system's.
struct Rule: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(Theme.line)
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// The bar across the top of the window, under the system's title bar: the
/// surface with a line under it. The brand stands at its left; what the
/// window does stands at its right.
struct Bar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 16) {
            content()
        }
        .frame(height: Theme.barHeight)
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity)
        .background(Theme.surface)
        .overlay(alignment: .bottom) { Rule() }
    }
}

/// The app as the family shows it at the top left of the window: the icon and
/// its name, in the ink and the weight of the family's.
struct Brand: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(nsImage: Icons.appIcon)
                .resizable()
                .frame(width: 26, height: 26)
                .clipShape(.rect(cornerRadius: 6))
                .shadow(color: Theme.shadow.opacity(0.12), radius: 1, y: 1)
            Text(L("Mac 解霸"))
                .font(Theme.body.weight(.semibold))
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// The window's own background made a color of the family, so the title bar
/// and the sheets take the same tone as what is under them.
struct WindowTint: View {
    let color: String

    var body: some View {
        WindowTint.Tint(color: color).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private struct Tint: NSViewRepresentable {
        let color: String

        func makeNSView(context: Context) -> NSView { Ground(color: color) }

        func updateNSView(_ view: NSView, context: Context) {}

        final class Ground: NSView {
            let color: String

            init(color: String) {
                self.color = color
                super.init(frame: .zero)
            }

            required init?(coder: NSCoder) { nil }

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                window?.backgroundColor = Theme.ns(color)
            }
        }
    }
}

/// What a panel stands on: the surface, with the family's one shade under it,
/// black in the dark. The shade is the shape's alone, as a panel holds views
/// of AppKit beside the rest, and they are not to be drawn again off screen
/// for it.
private struct PaneGround: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.paneRadius)
            .fill(Theme.surface)
            .shadow(color: scheme == .dark ? Color.black.opacity(0.4) : Theme.shadow.opacity(0.12), radius: 1, y: 1)
    }
}

/// The paper with the wash of the accent at its top left, where each window
/// of the family has it: faint, and gone before a third of the way across.
private struct Wash: View {
    var body: some View {
        GeometryReader { frame in
            Circle()
                .fill(RadialGradient(colors: [Theme.wash, .clear], center: .center, startRadius: 0, endRadius: 280))
                .frame(width: 900, height: 900)
                .scaleEffect(x: 1, y: 420 / 900)
                .position(x: frame.size.width * 0.12, y: -frame.size.height * 0.08)
        }
    }
}

extension View {
    /// The paper behind this, the window's own background included. The color
    /// is laid under the content as well: a sheet's background is the system's
    /// to set, and it does not keep what the window was given.
    func paperWindow(washed: Bool = false) -> some View {
        lineSpacing(Theme.bodyLineSpacing)
            .background { if washed { Wash() } }
            .background(Theme.paper)
            .background(WindowTint(color: "paper"))
    }

    /// A dialog's ground: the surface, as the family's dialogs are. A sheet
    /// is the dialog here, so the sheet is the surface.
    func dialogSheet() -> some View {
        lineSpacing(Theme.dialogLineSpacing)
            .background(Theme.surface)
            .background(WindowTint(color: "surface"))
    }

    /// A panel of the family's: the surface, edged with a line, with the
    /// family's faint shade under it. The panels of its windows run from the
    /// bar to the bottom of the window, with a gap of the paper between them.
    func pane() -> some View {
        background { PaneGround() }
            .clipShape(.rect(cornerRadius: Theme.paneRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.paneRadius).strokeBorder(Theme.line))
    }

    /// A card: the surface, edged with a line, on the paper. Flat: the
    /// family's cards have no shade under them.
    func card(radius: CGFloat = Theme.cardRadius) -> some View {
        background(Theme.surface)
            .clipShape(.rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.line))
    }

    /// The strip along the bottom of a dialog with its buttons, the line over it.
    func dialogFoot() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 14)
            .overlay(alignment: .top) { Rule() }
    }

    /// What floats over the content for a moment: a capsule of the surface
    /// with the family's one shadow. A plain color, as materials and glass do
    /// not stay behind what they are the background of beside an AppKit view.
    func floatingCapsule() -> some View {
        background(Theme.surface, in: .capsule)
            .overlay(Capsule().strokeBorder(Theme.line))
            .shadow(color: Theme.shadow.opacity(0.22), radius: 14, y: 5)
    }
}
