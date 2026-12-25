import AppKit
import SwiftUI
import XCTest
@testable import MacUnzip

/// Anti-drift tests for Visual KV v1.1 (Kangzhe Design 8.0 Liquid Glass).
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

    private func luminance(_ name: String, in scheme: ColorScheme) -> Float {
        let c = resolved(name, in: scheme)
        return 0.2126 * c.linearRed + 0.7152 * c.linearGreen + 0.0722 * c.linearBlue
    }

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

    func testTheColorsAreTheFamilys() {
        let kv: [String: (light: UInt32, dark: UInt32)] = [
            "canvas": (0xFBFCFD, 0x0F1115),
            "dataSurface": (0xFFFFFF, 0x15181F),
            "dataSubtle": (0xF6F8FA, 0x1B1F28),
            "elevated": (0xFFFFFF, 0x232834),
            "line": (0xE5E9EF, 0x262C38),
            "lineStrong": (0xCBD2DA, 0x3A4252),
            "ink": (0x0F1115, 0xF3F5F8),
            "ink2": (0x404040, 0xC9CFD9),
            "ink3": (0x64676B, 0x8E96A4),
            "ink4": (0x808080, 0x68707E),
            "accent": (0xF79009, 0xF59E0B),
            "accentGradientStart": (0xFFB01F, 0xFBBF24),
            "accentGradientEnd": (0xF79009, 0xF59E0B),
            "accentHover": (0xE68000, 0xFBBF24),
            "accentActive": (0xD97300, 0xD97706),
            "inkOnAccent": (0x0F1115, 0x0F1115),
            "textAccent": (0xB45309, 0xFBBF24),
            "textAccentHover": (0x92400E, 0xFDE68A),
            "inkOnRisk": (0xFFFFFF, 0x0F1115),
            "risk": (0xC00000, 0xF87171),
            "high": (0xBE123C, 0xFB7185),
            "warn": (0x92400E, 0xFBBF24),
            "info": (0x1D4ED8, 0x60A5FA),
            "ok": (0x15803D, 0x4ADE80),
        ]
        for (name, looks) in kv.sorted(by: { $0.key < $1.key }) {
            Self.close(channels(name, in: .light), Self.linear(looks.light), name + ", light")
            Self.close(channels(name, in: .dark), Self.linear(looks.dark), name + ", dark")
        }
    }

    func testDarkSurfaceElevationIsStrictlyMonotonic() {
        let canvas = luminance("canvas", in: .dark)
        let dataSurface = luminance("dataSurface", in: .dark)
        let dataSubtle = luminance("dataSubtle", in: .dark)
        let elevated = luminance("elevated", in: .dark)
        XCTAssertLessThan(canvas, dataSurface)
        XCTAssertLessThan(dataSurface, dataSubtle)
        XCTAssertLessThan(dataSubtle, elevated)
    }

    func testLightCanvasIsCoolNotWarmPaper() {
        let canvas = resolved("canvas", in: .light)
        XCTAssertGreaterThanOrEqual(canvas.linearBlue, canvas.linearRed)
    }

    func testColorDecouplingBetweenInteractiveAndAlertsAndBrand() {
        for scheme in [ColorScheme.light, .dark] {
            let accent = resolved("accent", in: scheme)
            let risk = resolved("risk", in: scheme)
            let high = resolved("high", in: scheme)
            let warn = resolved("warn", in: scheme)
            let brand = resolved("brandAnchor", in: scheme)

            XCTAssertGreaterThan(accent.linearRed, accent.linearBlue)
            XCTAssertNotEqual(high, risk)
            XCTAssertNotEqual(high, accent)
            XCTAssertNotEqual(high, warn)
            XCTAssertGreaterThan(risk.linearRed, risk.linearBlue, "\(scheme) risk must remain warm")
            XCTAssertGreaterThan(high.linearRed, high.linearBlue, "\(scheme) high must remain warm")
            XCTAssertGreaterThan(warn.linearRed, warn.linearBlue, "\(scheme) warn must remain warm")
            XCTAssertGreaterThan(brand.linearRed, brand.linearBlue, "\(scheme) brand anchor must remain amber")

            XCTAssertNotEqual(accent, warn)
            XCTAssertNotEqual(accent, risk)
            XCTAssertNotEqual(accent, brand)
        }
    }

    func testActionContrast() {
        for scheme in [ColorScheme.light, .dark] {
            func contrast(_ a: String, _ b: String) -> Float {
                let x = luminance(a, in: scheme), y = luminance(b, in: scheme)
                return (max(x, y) + 0.05) / (min(x, y) + 0.05)
            }
            for background in ["accent", "accentGradientStart", "accentGradientEnd"] {
                XCTAssertGreaterThanOrEqual(contrast("inkOnAccent", background), 7)
            }
            XCTAssertGreaterThanOrEqual(contrast("inkOnRisk", "risk"), 4.5)
            for text in ["textAccent", "textAccentHover", "high"] {
                XCTAssertGreaterThanOrEqual(contrast(text, "dataSurface"), 4.5)
            }
        }
    }

    func testTheSystemsControlsAreGivenTheFamilysAccent() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "NSAccentColorName") as? String, "AccentColor")
        for scheme in [ColorScheme.light, .dark] {
            XCTAssertEqual(resolved("AccentColor", in: scheme), resolved("accent", in: scheme), "\(scheme)")
        }
    }

    private static func close(_ resolved: [Float], _ token: [Float], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(resolved.count, token.count, what, file: file, line: line)
        for (index, pair) in zip(resolved, token).enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: 0.0015, "\(what), channel \(index)", file: file, line: line)
        }
    }
}
