import SwiftUI

/// Borderless macOS icon button style with clear hover, pressed, and active highlight states.
struct HoverIconButtonStyle: ButtonStyle {
    var isActive: Bool = false
    var cornerRadius: CGFloat = 6
    var horizontalPadding: CGFloat = 4
    var verticalPadding: CGFloat = 3

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(backgroundColor(isPressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
            .animation(.easeInOut(duration: 0.12), value: isHovered)
            .animation(.easeInOut(duration: 0.08), value: configuration.isPressed)
    }

    private func backgroundColor(isPressed: Bool) -> Color {
        guard isEnabled else { return .clear }
        if isPressed {
            return isActive ? Color.accentColor.opacity(0.24) : Color.primary.opacity(0.14)
        }
        if isHovered {
            return isActive ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.08)
        }
        return isActive ? Color.accentColor.opacity(0.14) : .clear
    }
}

/// Subtle hover highlight wrapper for controls like Menu labels or custom tabs that do not use `ButtonStyle`.
struct HoverHighlightModifier: ViewModifier {
    var isActive: Bool = false
    var cornerRadius: CGFloat = 6
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(
                isHovered
                    ? (isActive ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.08))
                    : (isActive ? Color.accentColor.opacity(0.14) : Color.clear),
                in: RoundedRectangle(cornerRadius: cornerRadius)
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .onHover { isHovered = $0 }
            .animation(.easeInOut(duration: 0.12), value: isHovered)
    }
}

extension View {
    func hoverHighlight(isActive: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        modifier(HoverHighlightModifier(isActive: isActive, cornerRadius: cornerRadius))
    }
}
