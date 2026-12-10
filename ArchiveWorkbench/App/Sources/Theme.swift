import AppKit
import SwiftUI

/// The look of the family of apps this is one of, named by meaning: a paper
/// background, white surfaces on it, one warm gray for text from dark to
/// faint, and a single amber accent. The values are not here. They are the
/// family's design tokens, and `Scripts/make_theme.py` writes them into the
/// asset catalog as colour sets with a light and a dark look, so the app
/// follows the system's appearance by itself.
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
    /// A bar across the window: the tabs, the path.
    static let paper2 = color("paper2")
    /// A card, a dialog, what floats over the content.
    static let surface = color("surface")
    /// A note, a field of its own.
    static let surface2 = color("surface2")
    /// A well something sits in, a row or a chip under the pointer.
    static let surface3 = color("surface3")
    /// The edge of a surface, and the stronger one where it has to be found.
    static let line = color("line")
    static let lineStrong = color("lineStrong")
    /// Text: the main, the body, the secondary, the faint.
    static let ink = color("ink")
    static let ink2 = color("ink2")
    static let ink3 = color("ink3")
    static let ink4 = color("ink4")
    /// The one accent: links, selection, the focus.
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
    /// What floats over the content is shaded with, and the wash of the
    /// accent at the top left of a window.
    static let shadow = color("shadow")
    static let wash = color("wash")

    /// What the main action of a dialog is filled with.
    static let accentFill = LinearGradient(colors: [color("accentFillTop"), color("accentFillBottom")], startPoint: .top, endPoint: .bottom)

    /// The corners of a card, and of a control.
    static let cardRadius: CGFloat = 10
    static let controlRadius: CGFloat = 8

    /// The same colors for AppKit, which draws the list and the windows.
    static func ns(_ name: String) -> NSColor {
        NSColor(named: NSColor.Name(name)) ?? .labelColor
    }
}

/// The main action of a dialog: filled with the accent's gradient and titled
/// in the ink, the way the family's other apps draw theirs.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(Theme.inkOnAccent)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Theme.accentFill, in: .rect(cornerRadius: Theme.controlRadius))
            // The light line along the top edge that makes the fill look raised.
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: Theme.controlRadius)
                    .strokeBorder(Theme.surface.opacity(0.35), lineWidth: 1)
                    .padding(.bottom, 1)
                    .blendMode(.plusLighter)
            }
            .shadow(color: Theme.accent.opacity(0.30), radius: 0.5, y: 1)
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Any other button of a dialog: the surface, edged, titled in the ink.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(hovering ? Theme.surface2 : Theme.surface, in: .rect(cornerRadius: Theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(hovering ? Theme.ink4 : Theme.lineStrong))
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .offset(y: configuration.isPressed ? 1 : 0)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The window's own background made the paper, so the title bar and the
/// toolbars over the content take the same tone as what is under them.
struct PaperWindow: View {
    var body: some View {
        Tint().frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private struct Tint: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView { View() }

        func updateNSView(_ view: NSView, context: Context) {}

        final class View: NSView {
            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                window?.backgroundColor = Theme.ns("paper")
            }
        }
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
        background { if washed { Wash() } }
            .background(Theme.paper)
            .background(PaperWindow())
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
