import SwiftUI

/// Materials for floating controls. Liquid Glass is used only on iOS 26 and
/// later; on iOS 18–25 the same shapes read as a regular material instead.
extension View {
    /// A floating capsule, for undo bars and other one-line controls.
    @ViewBuilder
    func glassChip() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            fallbackChip()
        }
        #else
        fallbackChip()
        #endif
    }

    @ViewBuilder
    private func fallbackChip() -> some View {
        background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(.separator.opacity(0.4), lineWidth: 0.5))
    }

    /// A floating rounded surface, for small panels over content.
    @ViewBuilder
    func glassSurface(cornerRadius: CGFloat = 20) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            fallbackSurface(cornerRadius: cornerRadius)
        }
        #else
        fallbackSurface(cornerRadius: cornerRadius)
        #endif
    }

    @ViewBuilder
    private func fallbackSurface(cornerRadius: CGFloat) -> some View {
        background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.separator.opacity(0.4), lineWidth: 0.5))
    }
}
