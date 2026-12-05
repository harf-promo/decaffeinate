import AppKit
import SwiftUI
import XCTest

@testable import Decaffeinate

/// WCAG 2.1 relative-luminance and contrast-ratio tests for HarfTheme tokens
/// and key light/dark foreground-on-surface combinations.
final class ContrastTests: XCTestCase {

    private struct SRGB: Equatable {
        let r: Double
        let g: Double
        let b: Double

        init(r: Double, g: Double, b: Double) {
            self.r = r
            self.g = g
            self.b = b
        }

        init(hex: UInt) {
            self.r = Double((hex >> 16) & 0xFF) / 255.0
            self.g = Double((hex >> 8) & 0xFF) / 255.0
            self.b = Double(hex & 0xFF) / 255.0
        }

        /// WCAG 2.1 relative luminance (sRGB transfer function).
        var relativeLuminance: Double {
            0.2126 * Self.linearize(r)
                + 0.7152 * Self.linearize(g)
                + 0.0722 * Self.linearize(b)
        }

        /// Standard sRGB source-over alpha compositing onto an opaque background.
        func composited(over background: SRGB, alpha: Double) -> SRGB {
            SRGB(
                r: r * alpha + background.r * (1.0 - alpha),
                g: g * alpha + background.g * (1.0 - alpha),
                b: b * alpha + background.b * (1.0 - alpha)
            )
        }

        private static func linearize(_ channel: Double) -> Double {
            if channel <= 0.04045 {
                return channel / 12.92
            }
            return pow((channel + 0.055) / 1.055, 2.4)
        }
    }

    private enum AppearanceMode: String, CaseIterable {
        case light
        case dark

        var nsAppearance: NSAppearance {
            let name: NSAppearance.Name = self == .dark ? .darkAqua : .aqua
            return NSAppearance(named: name)!
        }
    }

    private static let wcagAANormalText = 4.5
    private static let wcagUIComponent = 3.0

    private func resolve(_ color: Color, in mode: AppearanceMode) throws -> SRGB {
        let nsColor = NSColor(color)
        var resolved: NSColor?
        mode.nsAppearance.performAsCurrentDrawingAppearance {
            resolved = nsColor.usingColorSpace(.sRGB)
        }
        let srgb = try XCTUnwrap(resolved, "Failed to resolve color in \(mode.rawValue) appearance")
        return SRGB(
            r: Double(srgb.redComponent),
            g: Double(srgb.greenComponent),
            b: Double(srgb.blueComponent)
        )
    }

    private func contrastRatio(_ first: SRGB, _ second: SRGB) -> Double {
        let l1 = first.relativeLuminance
        let l2 = second.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    private func assertContrast(
        foreground: Color,
        background: Color,
        in mode: AppearanceMode,
        minimum: Double,
        label: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let fg = try resolve(foreground, in: mode)
        let bg = try resolve(background, in: mode)
        let ratio = contrastRatio(fg, bg)
        XCTAssertGreaterThanOrEqual(
            ratio,
            minimum,
            "\(label) (\(mode.rawValue)) contrast \(String(format: "%.2f", ratio)):1 is below \(minimum):1",
            file: file,
            line: line
        )
    }

    // MARK: - WCAG Formula Sanity

    func testRelativeLuminanceAndContrastFormulaSanity() {
        let black = SRGB(hex: 0x000000)
        let white = SRGB(hex: 0xFFFFFF)

        XCTAssertEqual(black.relativeLuminance, 0.0, accuracy: 1e-6)
        XCTAssertEqual(white.relativeLuminance, 1.0, accuracy: 1e-6)
        XCTAssertEqual(contrastRatio(black, white), 21.0, accuracy: 1e-4)
        XCTAssertEqual(contrastRatio(white, black), 21.0, accuracy: 1e-4)
        XCTAssertEqual(contrastRatio(black, black), 1.0, accuracy: 1e-6)
        XCTAssertEqual(contrastRatio(white, white), 1.0, accuracy: 1e-6)
    }

    // MARK: - HarfTheme Semantic Inks on Paper Surfaces

    func testSemanticInksMeetWCAGAAOnAllPaperSurfaces() throws {
        let inks: [(String, Color)] = [
            ("ink1", .ink1),
            ("ink2", .ink2),
            ("ink3", .ink3),
            ("inkDisabled", .inkDisabled),
            ("accentText", .accentText),
        ]
        let surfaces: [(String, Color)] = [
            ("paper", .paper),
            ("paper2", .paper2),
            ("paper3", .paper3),
            ("paper4", .paper4),
        ]

        for mode in AppearanceMode.allCases {
            for (inkName, ink) in inks {
                for (surfaceName, surface) in surfaces {
                    try assertContrast(
                        foreground: ink,
                        background: surface,
                        in: mode,
                        minimum: Self.wcagAANormalText,
                        label: "\(inkName) on \(surfaceName)"
                    )
                }
            }
        }
    }

    // MARK: - Settings Sidebar Selection (Phase 6a Fix)

    @MainActor
    func testSettingsSidebarSelectionMeetsWCAGAAInLightAndDark() throws {
        for mode in AppearanceMode.allCases {
            let card = try resolve(Theme.nightcap.card, in: mode)
            let green = try resolve(.harfGreen, in: mode)
            let selectionBackground = green.composited(
                over: card,
                alpha: SettingsView.sidebarSelectionFillOpacity
            )
            let foreground = try resolve(SettingsView.sidebarSelectedForeground, in: mode)
            let ratio = contrastRatio(foreground, selectionBackground)

            XCTAssertGreaterThanOrEqual(
                ratio,
                Self.wcagAANormalText,
                "Settings sidebar selected row (\(mode.rawValue)) contrast \(String(format: "%.2f", ratio)):1 is below \(Self.wcagAANormalText):1"
            )
        }

        // Regression guard: the former fixed 0x3D5A14 failed dark-mode contrast (< 3.0:1).
        let darkCard = try resolve(Theme.nightcap.card, in: .dark)
        let darkGreen = try resolve(.harfGreen, in: .dark)
        let darkSelection = darkGreen.composited(
            over: darkCard,
            alpha: SettingsView.sidebarSelectionFillOpacity
        )
        let legacyDarkRatio = contrastRatio(SRGB(hex: 0x3D5A14), darkSelection)
        XCTAssertLessThan(legacyDarkRatio, Self.wcagUIComponent)
    }

    // MARK: - Buttons, Status Pills & Emphasis Rules

    func testButtonsStatusPillsAndEmphasisRulesMeetWCAG() throws {
        for mode in AppearanceMode.allCases {
            // HarfButtonStyle(.primary): paper text on ink1 fill.
            try assertContrast(
                foreground: .paper,
                background: .ink1,
                in: mode,
                minimum: Self.wcagAANormalText,
                label: "paper on ink1 (primary button)"
            )

            // HarfButtonStyle(.accent) & HarfPill(.live): onGreen text on brand green fills.
            try assertContrast(
                foreground: .onGreen,
                background: .harfGreen,
                in: mode,
                minimum: Self.wcagAANormalText,
                label: "onGreen on harfGreen"
            )
            try assertContrast(
                foreground: .onGreen,
                background: .greenHover,
                in: mode,
                minimum: Self.wcagAANormalText,
                label: "onGreen on greenHover"
            )

            // High-contrast emphasis rule on primary surfaces (WCAG 1.4.11 >= 3:1).
            try assertContrast(
                foreground: .ruleStrong,
                background: .paper,
                in: mode,
                minimum: Self.wcagUIComponent,
                label: "ruleStrong on paper"
            )
            try assertContrast(
                foreground: .ruleStrong,
                background: .paper2,
                in: mode,
                minimum: Self.wcagUIComponent,
                label: "ruleStrong on paper2"
            )
        }

        // Stamped HarfPill status pairs (fixed light-tint badges).
        let statusPairs: [(String, Color, Color)] = [
            ("positiveDeep on positiveTint", .positiveDeep, .positiveTint),
            ("warningDeep on warningTint", .warningDeep, .warningTint),
            ("criticalDeep on criticalTint", .criticalDeep, .criticalTint),
            ("infoDeep on infoTint", .infoDeep, .infoTint),
        ]
        for (label, fg, bg) in statusPairs {
            try assertContrast(
                foreground: fg,
                background: bg,
                in: .light,
                minimum: Self.wcagAANormalText,
                label: label
            )
        }
    }

    // MARK: - Review Follow-ups (PRs #52, #55)

    func testPrimaryButtonHoverLabelMeetsWCAGAAInLightAndDark() throws {
        for mode in AppearanceMode.allCases {
            try assertContrast(
                foreground: .paper,
                background: .primaryHover,
                in: mode,
                minimum: Self.wcagAANormalText,
                label: "paper on primaryHover (primary button hover)"
            )
        }
    }

    @MainActor
    func testAboutShortcutsDetailMeetsWCAGAAInLightAndDark() throws {
        for mode in AppearanceMode.allCases {
            // The About page sits on the window ground or a raised card.
            for (name, surface) in [("paper", Color.paper), ("card", Theme.nightcap.card)] {
                try assertContrast(
                    foreground: SettingsView.aboutDetailInk,
                    background: surface,
                    in: mode,
                    minimum: Self.wcagAANormalText,
                    label: "About Shortcuts detail on \(name)"
                )
            }
        }
    }

    func testPressedGreenButtonLabelMeetsWCAGAAInLightAndDark() throws {
        for mode in AppearanceMode.allCases {
            try assertContrast(
                foreground: .onGreenPress,
                background: .greenPress,
                in: mode,
                minimum: Self.wcagAANormalText,
                label: "onGreenPress on greenPress (:active button)"
            )
        }
    }

    // MARK: - SleepWarningHUD Brand-Green Budget (Phase 6a Fix)

    func testSleepWarningHUDUsesAtMostOneBrandGreenMark() throws {
        let hits = try SourceScanner.scan(under: "Views") { line in
            line.contains("Color.harfGreen") || line.contains("variant: .accent")
        }.filter { $0.anchor.hasPrefix("Views/SleepWarningHUD.swift:") }

        XCTAssertLessThanOrEqual(
            hits.count,
            1,
            "SleepWarningHUD.swift must use at most one brand-green mark per docs/DESIGN.md; found \(hits.count): \(hits.map(\.report).joined(separator: ", "))"
        )
    }
}
