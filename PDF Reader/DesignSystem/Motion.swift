import SwiftUI
import UIKit

extension DesignSystem {
    /// Animation tokens shared across feature modules.
    /// Pair with `GlassEffectTransition.matchedGeometry` when morphing glass surfaces.
    enum Motion {
        static let snappy: Animation = .smooth(duration: 0.25)
        static let bouncy: Animation = .bouncy(duration: 0.4)
        static let gentle: Animation = .easeInOut(duration: 0.3)
        static let layout: Animation = .spring(duration: 0.42, bounce: 0.12)
        static let selection: Animation = .snappy(duration: 0.32, extraBounce: 0.06)
        static let content: Animation = .smooth(duration: 0.35)
        static let press: Animation = .snappy(duration: 0.16)
        static let release: Animation = .spring(duration: 0.38, bounce: 0.42)
        static let reduced: Animation = .easeInOut(duration: 0.2)

        static var prefersReduced: Bool { UIAccessibility.isReduceMotionEnabled }

        static func adaptive(_ animation: Animation, reduceMotion: Bool = prefersReduced) -> Animation {
            reduceMotion ? reduced : animation
        }

        static func transition(_ transition: AnyTransition, reduceMotion: Bool = prefersReduced) -> AnyTransition {
            reduceMotion ? .opacity : transition
        }

        static var itemTransition: AnyTransition {
            transition(.scale(scale: 0.92).combined(with: .opacity))
        }

        static var riseTransition: AnyTransition {
            transition(.move(edge: .bottom).combined(with: .opacity))
        }

        static var dropTransition: AnyTransition {
            transition(.move(edge: .top).combined(with: .opacity))
        }

        static var stateTransition: AnyTransition {
            transition(
                .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: 8)).combined(with: .scale(scale: 0.98)),
                    removal: .opacity
                )
            )
        }
    }
}

@discardableResult
func withMotion<Result>(
    _ animation: Animation = DesignSystem.Motion.snappy,
    _ body: () throws -> Result
) rethrows -> Result {
    try withAnimation(DesignSystem.Motion.adaptive(animation), body)
}

extension View {
    func motion<Value: Equatable>(_ animation: Animation = DesignSystem.Motion.snappy, value: Value) -> some View {
        modifier(MotionAnimationModifier(animation: animation, value: value))
    }

    func numericTransition() -> some View {
        modifier(NumericTransitionModifier())
    }
}

private struct MotionAnimationModifier<Value: Equatable>: ViewModifier {
    let animation: Animation
    let value: Value

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(DesignSystem.Motion.adaptive(animation, reduceMotion: reduceMotion), value: value)
    }
}

private struct NumericTransitionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.contentTransition(reduceMotion ? .opacity : .numericText())
    }
}
