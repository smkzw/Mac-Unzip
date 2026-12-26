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

    func testVis01DisabledSelectedAndSubtleAccentContrast() {
        func linearize(_ v: Float) -> Float {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }

        func toSRGB(_ linear: Float) -> Float {
            linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(max(0, linear), 1.0 / 2.4) - 0.055
        }

        func resolveNS(_ color: NSColor, isDark: Bool) -> [Float] {
            let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)!
            var out: [Float] = [0, 0, 0, 1]
            appearance.performAsCurrentDrawingAppearance {
                let srgb = color.usingColorSpace(.sRGB) ?? color
                out = [Float(srgb.redComponent), Float(srgb.greenComponent), Float(srgb.blueComponent), Float(srgb.alphaComponent)]
            }
            return out
        }

        func resolvedSRGB(_ name: String, in scheme: ColorScheme) -> [Float] {
            let c = resolved(name, in: scheme)
            return [toSRGB(c.linearRed), toSRGB(c.linearGreen), toSRGB(c.linearBlue), c.opacity]
        }

        func compositeSRGB(_ fg: [Float], over bg: [Float]) -> [Float] {
            let a = fg[3]
            return [
                fg[0] * a + bg[0] * (1 - a),
                fg[1] * a + bg[1] * (1 - a),
                fg[2] * a + bg[2] * (1 - a),
                1,
            ]
        }

        func lumSRGB(_ c: [Float]) -> Float {
            0.2126 * linearize(c[0]) + 0.7152 * linearize(c[1]) + 0.0722 * linearize(c[2])
        }

        func cr(_ a: [Float], _ b: [Float]) -> Float {
            let x = lumSRGB(a), y = lumSRGB(b)
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }

        func hexSRGB(_ hex: UInt32) -> [Float] {
            [Float((hex >> 16) & 0xFF) / 255, Float((hex >> 8) & 0xFF) / 255, Float(hex & 0xFF) / 255, 1]
        }

        for isDark in [false, true] {
            let scheme: ColorScheme = isDark ? .dark : .light
            let disabledInk = resolveNS(Theme.disabledInkNS, isDark: isDark)
            let disabledFill = resolveNS(Theme.disabledFillNS, isDark: isDark)
            let dataSurface = resolvedSRGB("dataSurface", in: scheme)
            let dataSubtle = resolvedSRGB("dataSubtle", in: scheme)
            let warnSoft = compositeSRGB(resolvedSRGB("warnSoft", in: scheme), over: dataSurface)
            let rowSelected = compositeSRGB(resolvedSRGB("rowSelected", in: scheme), over: dataSurface)
            let accentSoftOnSubtle = compositeSRGB(resolvedSRGB("accentSoft", in: scheme), over: dataSubtle)
            let ink2 = resolvedSRGB("ink2", in: scheme)
            let ink3 = resolvedSRGB("ink3", in: scheme)
            let accentTextOnSubtle = resolveNS(Theme.accentTextOnSubtleNS, isDark: isDark)
            let checkboxBorder = resolveNS(Theme.checkboxBorderNS, isDark: isDark)
            let inkOnAccent = resolvedSRGB("inkOnAccent", in: scheme)
            let accent = resolvedSRGB("accent", in: scheme)

            XCTAssertGreaterThanOrEqual(cr(disabledInk, disabledFill), 4.5, "\(scheme) disabledInk on disabledFill")
            XCTAssertGreaterThanOrEqual(cr(disabledInk, dataSurface), 4.5, "\(scheme) disabledInk on dataSurface")
            XCTAssertGreaterThanOrEqual(cr(disabledInk, dataSubtle), 4.5, "\(scheme) disabledInk on dataSubtle")
            XCTAssertGreaterThanOrEqual(cr(disabledInk, warnSoft), 4.5, "\(scheme) disabledInk on warnSoft")
            XCTAssertGreaterThanOrEqual(cr(ink2, rowSelected), 4.5, "\(scheme) ink2 on rowSelected")
            XCTAssertGreaterThanOrEqual(cr(accentTextOnSubtle, accentSoftOnSubtle), 4.5, "\(scheme) accentTextOnSubtle on accentSoft/dataSubtle")
            XCTAssertGreaterThanOrEqual(cr(ink3, dataSurface), 4.5, "\(scheme) ink3 on dataSurface")
            XCTAssertGreaterThanOrEqual(cr(checkboxBorder, dataSurface), 3.0, "\(scheme) checkboxBorder on dataSurface")
            XCTAssertGreaterThanOrEqual(cr(checkboxBorder, dataSubtle), 3.0, "\(scheme) checkboxBorder on dataSubtle")
            XCTAssertGreaterThanOrEqual(cr(inkOnAccent, accent), 7.0, "\(scheme) inkOnAccent on accent")
            let ok = resolvedSRGB("ok", in: scheme)
            let okSoftOnSurface = compositeSRGB(resolvedSRGB("okSoft", in: scheme), over: dataSurface)
            let warn = resolvedSRGB("warn", in: scheme)
            let warnSoftOnSurface = compositeSRGB(resolvedSRGB("warnSoft", in: scheme), over: dataSurface)
            XCTAssertGreaterThanOrEqual(cr(ink2, dataSubtle), 4.5, "\(scheme) Badge.plain ink2 on dataSubtle")
            XCTAssertGreaterThanOrEqual(cr(ok, okSoftOnSurface), 4.5, "\(scheme) Badge.ok ok on okSoft/dataSurface")
            XCTAssertGreaterThanOrEqual(cr(warn, warnSoftOnSurface), 4.5, "\(scheme) Badge.warn warn on warnSoft/dataSurface")
            if isDark {
                XCTAssertGreaterThanOrEqual(cr(ink2, hexSRGB(0x31343C)), 4.5, "dark ink2 on popover #31343C")
                XCTAssertGreaterThanOrEqual(cr(disabledInk, hexSRGB(0x3B3C41)), 4.5, "dark disabledInk on toolbar glass #3B3C41")
            }
        }
    }

    private static func close(_ resolved: [Float], _ token: [Float], _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(resolved.count, token.count, what, file: file, line: line)
        for (index, pair) in zip(resolved, token).enumerated() {
            XCTAssertEqual(pair.0, pair.1, accuracy: 0.0015, "\(what), channel \(index)", file: file, line: line)
        }
    }
}
