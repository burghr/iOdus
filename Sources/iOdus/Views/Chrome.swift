import SwiftUI

/// The top bar: the profile on the left, the status and the clock on the right.
struct TopBar: View {
    @EnvironmentObject private var model: AppModel
    let scale: CGFloat

    var body: some View {
        let s = scale
        HStack(spacing: 16 * s) {
            if model.canGoBack {
                Image(systemName: "chevron.left")
                    .font(.system(size: 24 * s, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 52 * s, height: 52 * s)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .contentShape(Circle())
                    .onTapGesture { model.back() }
                    .help("Back")
            }
            if !model.gamertag.isEmpty {
                avatar(s)
                VStack(alignment: .leading, spacing: 2 * s) {
                    Text(model.gamertag)
                        .font(.system(size: 22 * s, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    HStack(spacing: 6 * s) {
                        if let score = model.gamerscore {
                            GamerscoreMark(size: 16 * s)
                            Text(score.grouped)
                                .monospacedDigit()
                            Text("·")
                        }
                        Text("\(model.games.count) games")
                    }
                    .font(.system(size: 17 * s, weight: .regular))
                    .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer()
            HStack(spacing: 26 * s) {
                BellIndicator(unread: model.notifications.filter { !$0.read }.count, scale: s)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if model.statusPanel == .notifications { model.statusPanel = nil } else { model.openNotifications() }
                    }
                    .help("Notifications")
                ControllerIndicator(controllers: model.controllers, scale: s)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggleStatusPanel(.controllers) }
                    .help("Controllers")
                NetworkIndicator(status: model.network, scale: s)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggleStatusPanel(.network) }
                    .help("Network")
                TimelineView(.everyMinute) { context in
                    Text(context.date, format: .dateTime.hour().minute())
                        .monospacedDigit()
                }
            }
            .font(.system(size: 22 * s, weight: .regular))
            .foregroundStyle(Theme.textPrimary)
        }
        .overlay { gameSearch(s) }
    }

    /// The game search at the top middle, on the home screen and in the library.
    @ViewBuilder
    private func gameSearch(_ s: CGFloat) -> some View {
        switch model.screen {
        case .home where model.account == .ready && model.setup == nil:
            SearchBar(text: "", placeholder: "Search your games", focused: false, busy: false, scale: s,
                      onTap: { model.openLibrarySearch() }, onClear: {})
                .frame(width: 520 * s)
        case .library:
            SearchBar(text: model.librarySearch, placeholder: "Search your games",
                      focused: model.libraryFocus == .search, busy: false, scale: s,
                      onTap: { model.tapSearch() }, onClear: { model.clearSearch() })
                .frame(width: 520 * s)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func avatar(_ s: CGFloat) -> some View {
        if let picture = model.gamerpic {
            // The picture as the circle's fill: one shape, so its edge and the picture
            // cannot snap to different pixels (that left a line at the top).
            Circle()
                .fill(ImagePaint(image: Image(nsImage: picture), scale: 52 * s / max(picture.size.width, 1)))
                .frame(width: 52 * s, height: 52 * s)
        } else {
            Circle()
                .fill(LinearGradient(colors: [Theme.accentBright, Theme.accent],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 52 * s, height: 52 * s)
                .overlay(
                    Text(String(model.gamertag.prefix(1)).uppercased())
                        .font(.system(size: 24 * s, weight: .semibold))
                        .foregroundStyle(.white)
                )
        }
    }
}

/// A plain "G" in a circle for gamerscore. Not the Microsoft mark.
struct GamerscoreMark: View {
    let size: CGFloat

    var body: some View {
        Circle()
            .stroke(Theme.textSecondary, lineWidth: max(1, size * 0.12))
            .frame(width: size, height: size)
            .overlay(Text("G").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(Theme.textSecondary))
    }
}

enum FaceButton {
    case a, b, x, y

    var label: String {
        switch self { case .a: "A"; case .b: "B"; case .x: "X"; case .y: "Y" }
    }

    var color: Color {
        switch self { case .a: Theme.buttonA; case .b: Theme.buttonB; case .x: Theme.buttonX; case .y: Theme.buttonY }
    }
}

struct ButtonHint: Identifiable {
    let button: FaceButton
    let text: String
    var id: String { button.label }

    init(_ button: FaceButton, _ text: String) {
        self.button = button
        self.text = text
    }
}

/// The hint bar at the bottom right, as on the console. A click on a hint
/// does the same as the controller button, so a mouse can also go back.
struct ButtonHints: View {
    @EnvironmentObject private var model: AppModel
    let hints: [ButtonHint]
    let scale: CGFloat
    @State private var hovered: String?

    var body: some View {
        let s = scale
        HStack(spacing: 18 * s) {
            Spacer()
            ForEach(hints) { hint in
                HStack(spacing: 10 * s) {
                    Circle()
                        .fill(Color(white: 0.12))
                        .frame(width: 30 * s, height: 30 * s)
                        .overlay(
                            Text(hint.button.label)
                                .font(.system(size: 16 * s, weight: .bold))
                                .foregroundStyle(hint.button.color)
                        )
                    Text(hint.text)
                        .font(.system(size: 18 * s, weight: .regular))
                        .foregroundStyle(Theme.textPrimary)
                }
                .padding(.horizontal, 12 * s)
                .padding(.vertical, 6 * s)
                .background(hovered == hint.id ? Color.white.opacity(0.12) : .clear,
                            in: Capsule())
                .contentShape(Capsule())
                .onHover { inside in hovered = inside ? hint.id : (hovered == hint.id ? nil : hovered) }
                .onTapGesture { press(hint.button) }
            }
        }
    }

    private func press(_ button: FaceButton) {
        switch button {
        case .a: model.confirm()
        case .b: model.back()
        case .x: model.xPressed()
        case .y: model.focusSearch()
        }
    }
}

/// The white focus ring with a small lift.
struct FocusFrame: ViewModifier {
    let focused: Bool
    let scale: CGFloat
    var radius: CGFloat = Theme.cornerRadius

    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: radius * scale))
            .overlay {
                if focused {
                    RoundedRectangle(cornerRadius: (radius + 3) * scale)
                        .stroke(Theme.focusRing, lineWidth: 4 * scale)
                        .padding(-6 * scale)
                }
            }
            .scaleEffect(focused ? 1.06 : 1.0)
            .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 18 * scale, y: 8 * scale)
            .zIndex(focused ? 1 : 0)
            .animation(.easeOut(duration: 0.14), value: focused)
    }
}

extension View {
    func focusFrame(_ focused: Bool, scale: CGFloat, radius: CGFloat = Theme.cornerRadius) -> some View {
        modifier(FocusFrame(focused: focused, scale: scale, radius: radius))
    }
}

/// A thin download bar for a tile.
struct ProgressStrip: View {
    let progress: Double
    let scale: CGFloat

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(.black.opacity(0.55))
                Rectangle().fill(Theme.accentBright).frame(width: g.size.width * progress)
            }
        }
        .frame(height: 6 * scale)
    }
}

// MARK: - Scrolling lists

private struct SnapshotModeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while `--snapshot` renders a frame. ImageRenderer cannot draw a
    /// ScrollView, so lists then use an offset layout.
    var snapshotMode: Bool {
        get { self[SnapshotModeKey.self] }
        set { self[SnapshotModeKey.self] = newValue }
    }
}

/// A vertical list area with native, smooth scrolling for the mouse and the
/// trackpad. When the focus moves (D-pad or keys), the list scrolls only as far
/// as necessary to show the focused item, with a short animation. Each item
/// needs `.id(index)`. The area has extra space at the sides and the top for
/// the focus frame, which is larger than its item.
extension View {
    /// The scroll target of FocusScroll (the row or tile index). The ID sits on an
    /// invisible background, so that the view keeps the identity of its item.
    /// With .id(index) on the view itself, a new filter or a new order kept the old
    /// views at the same positions (old art, old icons, a correct count).
    func scrollAnchor(_ index: Int) -> some View {
        background(Color.clear.id(index))
    }
}

/// A ScrollView without indicators, or in `--snapshot` the content laid out
/// flat and clipped from its start (ImageRenderer cannot draw a ScrollView).
/// `margin` stands in for the scroll view's horizontal content margins there.
struct SnapshotScroll<Content: View>: View {
    @Environment(\.snapshotMode) private var snapshotMode
    let axis: Axis.Set
    var margin: CGFloat = 0
    @ViewBuilder let content: () -> Content

    var body: some View {
        if snapshotMode {
            let horizontal = axis == .horizontal
            content()
                .padding(.horizontal, horizontal ? margin : 0)
                .fixedSize(horizontal: horizontal, vertical: !horizontal)
                .frame(maxWidth: .infinity, maxHeight: horizontal ? nil : .infinity, alignment: .topLeading)
                .clipped()
        } else if axis == .horizontal {
            ScrollView(axis, showsIndicators: false, content: content)
                .modifier(DragToScroll())
        } else {
            ScrollView(axis, showsIndicators: false, content: content)
        }
    }
}

/// A mouse has no sideways wheel, so a horizontal scroll view also scrolls by
/// click-and-drag, and a flick carries on a little. A click without a drag still
/// reaches the tile.
private struct DragToScroll: ViewModifier {
    @State private var position = ScrollPosition()
    @State private var geometry: ScrollGeometry?
    @State private var start: CGFloat?

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { geometry = $1 }
            .simultaneousGesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { drag in
                        guard let geometry else { return }
                        let from = start ?? geometry.contentOffset.x
                        start = from
                        position.scrollTo(x: clamped(from - drag.translation.width))
                    }
                    .onEnded { drag in
                        guard let from = start else { return }
                        start = nil
                        withAnimation(.easeOut(duration: 0.4)) {
                            position.scrollTo(x: clamped(from - drag.predictedEndTranslation.width))
                        }
                    }
            )
    }

    private func clamped(_ x: CGFloat) -> CGFloat {
        guard let g = geometry else { return x }
        let low = -g.contentInsets.leading
        let high = max(low, g.contentSize.width + g.contentInsets.trailing - g.containerSize.width)
        return min(max(x, low), high)
    }
}

struct FocusScroll<ID: Hashable, Content: View>: View {
    @Environment(\.snapshotMode) private var snapshotMode
    /// The ID of the focused item: its index, or in a lazy grid the ID of its
    /// ForEach element (a lazy grid knows only those IDs of items not yet drawn).
    let focus: ID?
    let height: CGFloat
    let snapshotShift: CGFloat
    let scale: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        let s = scale
        let side = 60 * s, top = 16 * s
        Group {
            if snapshotMode {
                content()
                    .offset(y: -snapshotShift)
                    .padding(.horizontal, side)
                    .padding(.vertical, top)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(height: height + 2 * top, alignment: .top)
                    .clipped()
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        content()
                            .padding(.horizontal, side)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    // Room for the focus frame: a scroll to an item keeps this inset.
                    .safeAreaPadding(.vertical, top)
                    .scrollIndicators(.never)
                    .frame(height: height + 2 * top)
                    .onChange(of: focus) { _, new in
                        guard let new else { return }
                        withAnimation(.easeOut(duration: 0.22)) { proxy.scrollTo(new) }
                    }
                }
            }
        }
        .padding(.horizontal, -side)
        .padding(.top, -top)
    }
}
