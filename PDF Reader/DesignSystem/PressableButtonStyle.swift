import SwiftUI

struct PressableButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.97

    func makeBody(configuration: Configuration) -> some View {
        PressableBody(label: configuration.label, isPressed: configuration.isPressed, scale: scale)
    }
}

private struct PressableBody<Label: View>: View {
    let label: Label
    let isPressed: Bool
    let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        label
            .scaleEffect(isPressed && !reduceMotion ? scale : 1)
            .opacity(isPressed ? 0.88 : 1)
            .animation(
                reduceMotion
                    ? DesignSystem.Motion.reduced
                    : (isPressed ? DesignSystem.Motion.press : DesignSystem.Motion.release),
                value: isPressed
            )
    }
}

extension ButtonStyle where Self == PressableButtonStyle {
    static var pressable: PressableButtonStyle { PressableButtonStyle() }
}
