import AppKit
import SwiftUI
import XCTest
@testable import MacUnzip

/// The look is whole. A color set that is missing says nothing at run time
/// beyond a warning, and the view falls back to a color of the system's; one
/// written in a form the compiler reads another way comes out as another
/// color altogether, without a word either.
final class ThemeTests: XCTestCase {
    private func resolved(_ name: String, in scheme: ColorScheme) -> Color.Resolved {
        var environment = EnvironmentValues()
        environment.colorScheme = scheme
        return Color(name).resolve(in: environment)
    }

    private func channels(_ name: String, in scheme: ColorScheme) -> [Float] {
        let color = resolved(name, in: scheme)
        return [color.linearRed, color.linearGreen, color.linearBlue, color.opacity]
    }

    /// An sRGB color as a resolved color holds it: linear, and opaque.
    private static func linear(_ srgb: UInt32) -> [Float] {
        func channel(_ shift: UInt32) -> Float {
            let value = Float((srgb >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return [channel(16), channel(8), channel(0), 1]
    }

    func testEveryColorTheInterfaceNamesIsInTheCatalog() {
        for name in Theme.names {
            XCTAssertNotNil(NSColor(named: NSColor.Name(name)), name)
        }
    }

    func testEveryColorHasItsOwnDarkLook() {
        for name in Theme.names where !Theme.sameInBothLooks.contains(name) {
            XCTAssertNotEqual(resolved(name, in: .light), resolved(name, in: .dark), name)
        }
    }

    /// What the app is drawn in is what the family's tokens say, as the
    /// compiler made it. These few are the family's look itself: if the
    /// tokens move, this moves with them, on purpose.
    func testTheColorsAreTheFamilys() {
        let family: [String: (light: UInt32, dark: UInt32)] = [
            "paper": (0xF3F0EA, 0x141210), "paper2": (0xEAE6DE, 0x1B1815), "surface": (0xFFFFFF, 0x1F1C18),
            "line": (0xE5E0D7, 0x332E27), "ink": (0x1D1915, 0xF1ECE3), "ink3": (0x797066, 0x9C9387),
            "accent": (0xB4530A, 0xF6A12D), "accentSoft": (0xFDEECC, 0x3B2A11),
            "accentFillTop": (0xFFB01F, 0xFFAE2B), "accentFillBottom": (0xF78C00, 0xF08A00),
        ]
        for (name, looks) in family.sorted(by: { $0.key < $1.key }) {
            // Close enough for 8 bits; a step of one channel of a token is wider.
            Self.close(channels(name, in: .light), Self.linear(looks.light), name + ", light")
            Self.close(channels(name, in: .dark), Self.linear(looks.dark), name + ", dark")
        }
    }

    /// Channel for channel, to within a step of 8 bits.
    private static func close(_ resolved: [Float], _ token: [Float], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(resolved.count, token.count, what, file: file, line: line)
        for (index, pair) in zip(resolved, token).enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: 0.0015, "\(what), channel \(index)", file: file, line: line)
        }
    }

    /// The system's own controls (a selected row, a tick box, a link) take the
    /// accent from the color the app names for them: it has to be the family's.
    func testTheSystemsControlsAreGivenTheFamilysAccent() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSAccentColorName") as? String, "AccentColor")
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(resolved("AccentColor", in: scheme), resolved("accent", in: scheme), "\(scheme)")
        }
    }

    /// The accent's fill is a gradient, which a color set cannot hold: it is
    /// kept as its two stops, and they are not the same.
    func testTheAccentsFillIsAGradientOfTwoColors() {
        XCTAssertNotEqual(resolved("accentFillTop", in: .light), resolved("accentFillBottom", in: .light))
    }
}
