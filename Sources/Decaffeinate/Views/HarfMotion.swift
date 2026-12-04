import SwiftUI

// =====================================================================
// Harf motion primitives — x2 duration ladder & Reduce-Motion gating.
//
// This is the sole file under `Sources/Decaffeinate/Views/` permitted to
// invoke SwiftUI's raw `.animation(`, `withAnimation(`, and `.transition(`
// primitives (see `docs/DESIGN.md` §3 and `HarfAdherenceTests`). Every
// view-level motion site routes through these helpers so durations stay
// on `{0.05, 0.1, 0.2, 0.4, 0.8}` s and `@Environment(\.accessibilityReduceMotion)`
// disables non-essential motion cleanly.
// =====================================================================

enum HarfMotion {
    /// The x2 duration ladder in seconds: 50 / 100 / 200 / 400 / 800 ms.
    enum Duration {
        static let instant: Double = 0.05
        static let quick: Double = 0.1
        static let standard: Double = 0.2
        static let deliberate: Double = 0.4
        static let slow: Double = 0.8

        /// All sanctioned ladder rungs, exposed for conformance tests.
        static let all: [Double] = [instant, quick, standard, deliberate, slow]
    }

    /// Button press micro-feedback (50 ms ease-out).
    static let press: Animation = .easeOut(duration: Duration.instant)
    /// Hover state feedback (100 ms ease-out).
    static let hover: Animation = .easeOut(duration: Duration.quick)
    /// Disclosure and page-step transitions (200 ms ease-in-out).
    static let disclosure: Animation = .easeInOut(duration: Duration.standard)

    /// Named view transitions that degrade to `.identity` under Reduce Motion.
    enum TransitionStyle: Equatable, Sendable {
        case slideLeading
        case identity

        var transition: AnyTransition {
            switch self {
            case .slideLeading:
                return .asymmetric(
                    insertion: .move(edge: .trailing).combined(with: .opacity),
                    removal: .move(edge: .leading).combined(with: .opacity))
            case .identity:
                return .identity
            }
        }
    }

    /// Resolves `animation` to `nil` when Reduce Motion is enabled.
    static func resolvedAnimation(_ animation: Animation?, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    /// Resolves `style` to `.identity` when Reduce Motion is enabled.
    static func resolvedTransitionStyle(
        _ style: TransitionStyle, reduceMotion: Bool
    ) -> TransitionStyle {
        reduceMotion ? .identity : style
    }

    /// Runs `body` inside `withAnimation(animation)` when Reduce Motion is off,
    /// or directly without animation when Reduce Motion is enabled.
    @discardableResult
    static func perform<Result>(
        _ animation: Animation = disclosure,
        reduceMotion: Bool,
        _ body: () throws -> Result
    ) rethrows -> Result {
        if reduceMotion {
            return try body()
        }
        return try withAnimation(animation, body)
    }
}

private struct HarfAnimationModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation?
    let value: Value

    func body(content: Content) -> some View {
        content.animation(
            HarfMotion.resolvedAnimation(animation, reduceMotion: reduceMotion),
            value: value)
    }
}

private struct HarfTransitionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let style: HarfMotion.TransitionStyle

    func body(content: Content) -> some View {
        content.transition(
            HarfMotion.resolvedTransitionStyle(style, reduceMotion: reduceMotion).transition)
    }
}

extension View {
    /// Applies `animation` for changes to `value`, suppressing motion when
    /// Reduce Motion is enabled.
    func harfAnimation<Value: Equatable>(
        _ animation: Animation?, value: Value
    ) -> some View {
        modifier(HarfAnimationModifier(animation: animation, value: value))
    }

    /// Applies a named Harf transition that degrades to `.identity` when
    /// Reduce Motion is enabled.
    func harfTransition(_ style: HarfMotion.TransitionStyle) -> some View {
        modifier(HarfTransitionModifier(style: style))
    }
}
