import SwiftUI

/// The hint of the view under the pointer. `HoverHintLayer` draws it above the
/// page, so that a tile or a scroll view does not clip it.
struct HoverHintItem {
    let text: String
    let bounds: Anchor<CGRect>
}

private struct HoverHintKey: PreferenceKey {
    static let defaultValue: HoverHintItem? = nil
    static func reduce(value: inout HoverHintItem?, nextValue: () -> HoverHintItem?) { value = value ?? nextValue() }
}

private struct HoverHint: ViewModifier {
    let text: String
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .onHover { hovered = $0 }
            .anchorPreference(key: HoverHintKey.self, value: .bounds) { hovered ? HoverHintItem(text: text, bounds: $0) : nil }
    }
}

private struct HoverHintLayer: ViewModifier {
    let scale: CGFloat

    func body(content: Content) -> some View {
        let s = scale
        content.overlayPreferenceValue(HoverHintKey.self) { item in
            GeometryReader { geo in
                if let item {
                    let target = geo[item.bounds]
                    ZStack(alignment: .topLeading) {
                        Color.clear
                        Text(item.text)
                            .font(.system(size: 17 * s))
                            .foregroundStyle(Theme.textPrimary)
                            .lineSpacing(4 * s)
                            .fixedSize()
                            .padding(.horizontal, 14 * s)
                            .padding(.vertical, 10 * s)
                            .background(Color(white: 0.13), in: RoundedRectangle(cornerRadius: 6 * s))
                            .overlay(RoundedRectangle(cornerRadius: 6 * s).stroke(.white.opacity(0.2)))
                            .shadow(color: .black.opacity(0.6), radius: 10 * s, y: 4 * s)
                            // Below the view, with the same right edge, and always in the window.
                            .alignmentGuide(.leading) { size in
                                -max(12 * s, min(target.maxX, geo.size.width - 12 * s) - size.width)
                            }
                            .alignmentGuide(.top) { size in
                                -min(target.maxY + 8 * s, geo.size.height - size.height - 12 * s)
                            }
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Shows `text` while the pointer is on this view.
    func hoverHint(_ text: String) -> some View { modifier(HoverHint(text: text)) }

    /// Draws the hover hints of the views in this view.
    func hoverHintLayer(scale: CGFloat) -> some View { modifier(HoverHintLayer(scale: scale)) }
}
