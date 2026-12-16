import SwiftUI

extension View {
    /// A click on this view does something: the pointer becomes a hand over it.
    /// Set `enabled` to false while the click does nothing; the arrow then stays.
    /// A view that only takes the focus, or closes a panel, uses onTapGesture.
    func onClick(enabled: Bool = true, perform action: @escaping () -> Void) -> some View {
        onTapGesture(perform: action).pointerStyle(enabled ? .link : .default)
    }

    /// The dark area behind a panel: a click closes the panel. The arrow stays,
    /// also over the tiles of the page below.
    func onBackdropClick(perform action: @escaping () -> Void) -> some View {
        onTapGesture(perform: action).pointerStyle(.default)
    }
}
