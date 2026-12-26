import SwiftUI

// A macOS Button intercepts drags. Keep the existing tap and drop targets.
struct PanelRow: ViewModifier {
    let activate: () -> Void
    @FocusState private var focused: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(hovered ? 0.06 : 0))
                    .overlay {
                        if focused {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
            }
            .onTapGesture(perform: activate)
            .onHover { hovered = $0 }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.return, phases: .down) { _ in activate(); return .handled }
            .onKeyPress(.space, phases: .down) { _ in activate(); return .handled }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { activate() }
    }
}
