import AppKit
import SwiftUI

// =====================================================================
// Harf design foundation, ported to SwiftUI.
//
// The single source of brand vocabulary for the app. Mirrors the Harf
// design system (colors_and_type.css): two brand colours from the logo
// (grey + green), an ink/paper scale, a status family, a √2 spacing
// ladder, a 5/4 type scale, sharp corners, hairlines — not shadows.
//
// Rules that matter:
//  • Green is *punctuation* — one mark per surface, < 5%. Never a UI state.
//  • Active UI state uses `positive` (teal), not brand green.
//  • Brand green + ink/paper never theme-flip the way semantic surfaces do.
// =====================================================================

extension Color {
    /// Solid sRGB colour from a 0xRRGGBB literal.
    fileprivate init(hex: UInt) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }

    /// A colour that resolves to `light` in the light appearance and `dark`
    /// in the dark appearance — the SwiftUI equivalent of CSS `light-dark()`.
    fileprivate init(light: UInt, dark: UInt) {
        self.init(
            nsColor: NSColor(name: nil) { appearance in
                let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return NSColor(hex: isDark ? dark : light)
            })
    }

    // ── Brand (theme-independent — they belong to the brand, not the theme) ──
    static let harfGrey = Color(hex: 0x939598)
    /// Deeper sage-lime — the old #A4CD39 read as highlighter on Sleep Now
    /// and washed out the moon. Same family, less neon.
    static let harfGreen = Color(hex: 0x7EAE3C)
    static let greenHover = Color(hex: 0x6F9B32)
    static let greenPress = Color(hex: 0x5A8228)
    /// Green text legible on paper — green-900 in light mode, lifted sage-lime
    /// in dark mode so it meets WCAG AA on every paper surface and tinted selection.
    static let accentText = Color(light: 0x3D5A14, dark: 0x9BC952)
    /// grey-900 — the ONLY legal foreground on a green field (never theme-flips).
    static let onGreen = Color(hex: 0x1A1B1D)
    /// Fixed white foreground on `greenPress` (`0x5A8228`) — 4.51:1 (exact sRGB
    /// 4.508:1, >= 4.5:1 WCAG AA) in both light and dark appearances (never
    /// theme-flips, matching `greenPress`).
    static let onGreenPress = Color(hex: 0xFFFFFF)

    // ── Ink (text) — theme-aware ──
    static let ink1 = Color(light: 0x1A1B1D, dark: 0xF2F2F3)
    static let ink2 = Color(light: 0x4A4B4E, dark: 0xBBBBBE)
    static let ink3 = Color(light: 0x646669, dark: 0x939598)  // AA on every paper surface
    static let ink4 = Color(light: 0x939598, dark: 0x6E7073)
    static let inkDisabled = Color(light: 0x4A4B4E, dark: 0x939598)
    static let grey800 = Color(hex: 0x2A2B2D)
    /// Primary button hover fill, under a `paper` label.
    static let primaryHover = Color(light: 0x2A2B2D, dark: 0xBBBBBE)

    // ── Surfaces — theme-aware ──
    static let paper = Color(light: 0xFFFFFF, dark: 0x0F1011)
    static let paper2 = Color(light: 0xFAFAFA, dark: 0x16181A)
    static let paper3 = Color(light: 0xF2F2F3, dark: 0x1D1F22)
    static let paper4 = Color(light: 0xEAEAEC, dark: 0x25282B)

    // ── Rules / hairlines — theme-aware ──
    static let rule = Color(light: 0xE4E4E6, dark: 0x2A2D31)
    static let rule2 = Color(light: 0x9C9EA1, dark: 0x3E4146)  // control boundary (passes 1.4.11)
    static let ruleStrong = Color(light: 0x1A1B1D, dark: 0xFFFFFF)

    // ── Status family — each tint / default / deep. Fixed (stamped-tag colours
    //    read correctly in both themes, like the design system's pills). ──
    static let positive = Color(hex: 0x2F8C5A)
    static let positiveTint = Color(hex: 0xDCEFE3)
    static let positiveDeep = Color(hex: 0x175A37)
    static let warning = Color(hex: 0xD49A2A)
    static let warningTint = Color(hex: 0xF8EED0)
    static let warningDeep = Color(hex: 0x8C6310)
    static let critical = Color(hex: 0xC7432B)
    static let criticalTint = Color(hex: 0xF5D9D2)
    static let criticalDeep = Color(hex: 0x82230F)
    static let info = Color(hex: 0x3E78A8)
    static let infoTint = Color(hex: 0xDEEAF2)
    static let infoDeep = Color(hex: 0x1B4368)
}

extension NSColor {
    fileprivate convenience init(hex: UInt) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
    }
}

// =====================================================================
// Spacing — strict √2 ladder (4 · 8 · 12 · 16 · 24 · 32 · 48 · 64 · 96),
// plus two sub-grid optical offsets (1 · 2) for baseline nudges and pills.
// =====================================================================
enum Space {
    static let hairline: CGFloat = 1
    static let micro: CGFloat = 2
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 24
    static let s6: CGFloat = 32
    static let s7: CGFloat = 48
    static let s8: CGFloat = 64
    static let s9: CGFloat = 96
}

// =====================================================================
// Radii — sharp by default; one soft 4px corner (buttons/inputs); pills.
// =====================================================================
enum Radius {
    static let sharp: CGFloat = 0
    static let soft: CGFloat = 4
    /// Controls and small cards — buttons, HUD, auto-sleep row.
    static let control: CGFloat = 8
    /// Blocker rows and larger panels.
    static let card: CGFloat = 10
    static let pill: CGFloat = 999
}

/// Shared layout constants used across more than one view.
enum Metrics {
    /// The app-icon size in a blocker row; the expanded detail indents past it.
    static let rowIcon: CGFloat = 26
}

// =====================================================================
// Type — SF Pro at the Harf 5/4 scale + tracking + casing. (Geist is the
// design system's Latin face; the app keeps the system font but adopts
// the scale, tracking and UPPERCASE-tracked label voice.)
// =====================================================================
enum HarfFont {
    static let display = Font.system(size: 31, weight: .semibold)  // onboarding hero
    static let h2 = Font.system(size: 20, weight: .semibold)
    static let title = Font.system(size: 16, weight: .semibold)  // card headline / settings header
    static let lede = Font.system(size: 16, weight: .regular)  // onboarding body
    static let body = Font.system(size: 13, weight: .regular)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let caption = Font.system(size: 12, weight: .regular)
    static let micro = Font.system(size: 10, weight: .regular)
    static let eyebrow = Font.system(size: 10, weight: .semibold)
    static let code = Font.system(size: 13, weight: .regular, design: .monospaced)
    static let codeSmall = Font.system(size: 12, weight: .medium, design: .monospaced)
}

extension View {
    /// The tracked UPPERCASE small-caps label voice (eyebrows, section heads).
    func eyebrow(_ color: Color = .ink3) -> some View {
        self.font(HarfFont.eyebrow)
            .textCase(.uppercase)
            .tracking(1.1)
            .foregroundStyle(color)
    }

    /// A Dynamic-Type-aware system font at a Harf design size — scales with the
    /// user's text-size preference (unlike the fixed `HarfFont` tokens, which
    /// suit the fixed-size menu HUD). Use on resizable surfaces (onboarding,
    /// about) so low-vision users can read the explanatory copy.
    func scaledFont(
        _ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default,
        relativeTo style: Font.TextStyle = .body
    ) -> some View {
        modifier(ScaledSystemFont(size, weight: weight, design: design, relativeTo: style))
    }
}

/// Backs `View.scaledFont` — `@ScaledMetric` scales the point size relative to a
/// text style so a specific design size still honours Dynamic Type.
struct ScaledSystemFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(
        _ size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default,
        relativeTo style: Font.TextStyle = .body
    ) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

/// A 1px hairline rule — the system runs on these, not shadows.
struct Hairline: View {
    var color: Color = .rule
    var body: some View { Rectangle().fill(color).frame(height: 1) }
}

/// The Decaffeinate brand mark — crescent + one Z. Same geometry as the
/// Dock icon and the menu-bar glyph.
struct DecaffeinateMark: View {
    var size: CGFloat = 22

    var body: some View {
        Canvas { ctx, sz in
            let s = min(sz.width, sz.height)
            let rect = CGRect(
                x: (sz.width - s) / 2, y: (sz.height - s) / 2, width: s, height: s)
            for el in BrandMark.logo(in: rect) {
                // In-app the mark is line-art on paper: green moon/steam, and the
                // porcelain cup + stars render as adaptive ink (dark on light,
                // light on dark) since cream would vanish on white paper.
                let color: Color
                switch el.ink {
                case .moon: color = .harfGreen
                case .zzz: color = .ink2
                case .cream: color = .ink1
                case .well: color = Color(light: 0x1C2230, dark: 0x2A3140)
                }
                ctx.fill(Path(el.path), with: .color(color), style: FillStyle(eoFill: el.evenOdd))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// =====================================================================
// Button — primary is INK (darkens on hover); brand green is reserved for
// :active. Variants: primary · accent · ghost · destructive · text.
// =====================================================================
struct HarfButtonStyle: ButtonStyle {
    enum Variant { case primary, accent, ghost, destructive, text }
    enum Size { case regular, large, small }

    var variant: Variant = .primary
    var size: Size = .regular

    func makeBody(configuration: Configuration) -> some View {
        HarfButtonBody(variant: variant, size: size, configuration: configuration)
    }
}

private struct HarfButtonBody: View {
    let variant: HarfButtonStyle.Variant
    let size: HarfButtonStyle.Size
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(font)
            .lineLimit(1)
            .padding(.horizontal, padH)
            .padding(.vertical, padV)
            .foregroundStyle(fg)
            .background(bg)
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control)
                    .stroke(border, lineWidth: border == .clear ? 0 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: Radius.control))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .harfAnimation(HarfMotion.hover, value: hovering)
            .harfAnimation(HarfMotion.press, value: configuration.isPressed)
            .opacity(enabled ? 1 : 0.55)
    }

    private var pressed: Bool { configuration.isPressed }

    private var font: Font {
        switch size {
        case .small: return HarfFont.caption
        case .regular: return HarfFont.bodyMedium
        case .large: return Font.system(size: 16, weight: .semibold)
        }
    }
    private var padH: CGFloat { size == .small ? Space.s3 : Space.s4 }
    private var padV: CGFloat {
        switch size {
        case .small: return Space.s1
        case .regular: return Space.s2
        case .large: return Space.s3
        }
    }

    private var bg: Color {
        guard enabled else { return .paper3 }
        switch variant {
        case .primary: return pressed ? .greenPress : (hovering ? .primaryHover : .ink1)
        case .accent: return pressed ? .greenPress : (hovering ? .greenHover : .harfGreen)
        case .ghost: return pressed ? .greenPress : (hovering ? .ink1 : .clear)
        case .destructive: return pressed ? .criticalDeep : (hovering ? .critical : .paper)
        case .text: return .clear
        }
    }
    private var fg: Color {
        guard enabled else { return .inkDisabled }
        switch variant {
        case .primary: return pressed ? .onGreenPress : .paper
        case .accent: return pressed ? .onGreenPress : .onGreen
        case .ghost: return pressed ? .onGreenPress : (hovering ? .paper : .ink1)
        case .destructive: return (hovering || pressed) ? .paper : .criticalDeep
        case .text: return .ink1
        }
    }
    private var border: Color {
        switch variant {
        case .ghost: return (hovering || pressed) ? bg : .ink1
        case .destructive: return pressed ? .criticalDeep : .critical
        default: return .clear
        }
    }
}

// =====================================================================
// Pill / tag — sharp pill, hairline currentColor border, UPPERCASE label.
// Status tags read as stamped, not floating chips.
// =====================================================================
struct HarfPill: View {
    enum Variant { case neutral, positive, warning, critical, info, ink, live }
    let label: String
    var variant: Variant = .neutral
    var dot: Bool = false

    var body: some View {
        HStack(spacing: Space.s1) {
            if dot { Circle().fill(fg).frame(width: 5, height: 5) }
            Text(label).textCase(.uppercase).tracking(0.7)
        }
        .font(HarfFont.eyebrow)
        .padding(.horizontal, Space.s2)
        .padding(.vertical, Space.micro)
        .foregroundStyle(fg)
        .background(bg)
        .overlay(Capsule().stroke(border, lineWidth: border == .clear ? 0 : 1))
        .clipShape(Capsule())
    }

    private var fg: Color {
        switch variant {
        case .neutral: return .ink2
        case .positive: return .positiveDeep
        case .warning: return .warningDeep
        case .critical: return .criticalDeep
        case .info: return .infoDeep
        case .ink: return .paper
        case .live: return .onGreen
        }
    }
    private var bg: Color {
        switch variant {
        case .neutral: return .paper
        case .positive: return .positiveTint
        case .warning: return .warningTint
        case .critical: return .criticalTint
        case .info: return .infoTint
        case .ink: return .ink1
        case .live: return .harfGreen
        }
    }
    private var border: Color {
        switch variant {
        case .neutral: return .rule2
        case .ink, .live: return .clear
        default: return fg
        }
    }
}
