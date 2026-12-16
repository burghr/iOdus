import AppKit
import AVKit
import SwiftUI

/// A search box for a controller UI: no text field. The model receives the
/// keys, and this view only shows the text and a caret.
struct SearchBar: View {
    let text: String
    let placeholder: String
    let focused: Bool
    let busy: Bool
    let scale: CGFloat
    let onTap: () -> Void
    let onClear: () -> Void

    var body: some View {
        let s = scale
        HStack(spacing: 10 * s) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 1 * s) {
                Text(text.isEmpty && !focused ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? Theme.textSecondary : Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if focused {
                    Rectangle()
                        .fill(Theme.textPrimary)
                        .frame(width: 2 * s, height: 22 * s)
                }
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView().controlSize(.small).tint(.white)
            }
            if !text.isEmpty {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Theme.textSecondary)
                    .onClick(perform: onClear)
            }
        }
        .font(.system(size: 20 * s))
        .padding(.horizontal, 20 * s)
        .frame(height: 48 * s)
        .background(Color.black.opacity(0.45), in: Capsule())
        // A light border, so that the box stands out from dark and green backgrounds.
        .overlay(Capsule().strokeBorder(.white.opacity(focused ? 0.0 : 0.45), lineWidth: 1.5 * s))
        .focusFrame(focused, scale: s, radius: 24)
        .contentShape(Capsule())
        .onTapGesture(perform: onTap)
        .pointerStyle(.horizontalText)
    }
}

/// The Store: a search box, then rows of Game Pass and trending games,
/// or a grid of search results.
struct StoreView: View {
    @EnvironmentObject private var model: AppModel
    let scale: CGFloat
    @State private var pageHeight: CGFloat = 0     // The rows' scroll view
    @State private var rowHeight: CGFloat = 0      // One row with its heading and caption

    var body: some View {
        let s = scale
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 24 * s) {
                HStack(spacing: 32 * s) {
                    Text("Store")
                        .font(.system(size: 40 * s, weight: .semibold))
                    SearchBar(text: model.storeSearch,
                              placeholder: model.storeBrowse == nil ? "Search the Microsoft Store" : "Filter these games",
                              focused: model.storeFocus == .search,
                              busy: model.storeSearchState == .loading, scale: s,
                              onTap: { model.tapStoreSearch() },
                              onClear: { model.setStoreSearch("") })
                        .frame(width: 560 * s)
                }
                if model.showsStoreResults {
                    results(s, width: geo.size.width - Theme.sidePadding * 2 * s, height: geo.size.height)
                } else {
                    rows(s)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, Theme.sidePadding * s)
            .padding(.top, 150 * s)
        }
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.30), Theme.background],
                           startPoint: .top, endPoint: .center)
        )
    }

    @ViewBuilder
    private func rows(_ s: CGFloat) -> some View {
        switch model.storeState {
        case .loading where model.storeRows.isEmpty:
            HStack(spacing: 14 * s) {
                ProgressView().controlSize(.small).tint(.white)
                Text("Loading the Store…")
            }
            .font(.system(size: 22 * s))
            .foregroundStyle(Theme.textSecondary)
        case .failed(let message) where model.storeRows.isEmpty:
            Text("The Store could not load: \(message) Press X to try again.")
                .font(.system(size: 22 * s))
                .foregroundStyle(Theme.textSecondary)
        default:
            // A scroll view, so that a touchpad scrolls the page smoothly. The
            // controller moves the focus, and the page scrolls the focused row to the top.
            ScrollViewReader { proxy in
                SnapshotScroll(axis: .vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.storeRows.enumerated()), id: \.element.id) { r, row in
                            VStack(alignment: .leading, spacing: 16 * s) {  // Clear of the focus ring
                                Text(row.title)
                                    .font(.system(size: 24 * s, weight: .semibold))
                                    .lineLimit(1)
                                    .padding(.horizontal, Theme.sidePadding * s)
                                    // The focus ring grows past the tile; keep it off the heading.
                                    .padding(.bottom, 8 * s)
                                tileRow(row, r, s)
                                caption(row, r, s)
                            }
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height + 30 * s }) { rowHeight = $0 }
                            // The space above each row is part of it, so that a row scrolled
                            // to the top keeps its heading below the top fade.
                            .padding(.top, 30 * s)
                            .id(r)
                        }
                        // Room below the last row, so that every row, the last one too, can
                        // scroll to the top: no row is left cut under the search box. Not a
                        // content margin: on macOS that also takes the clicks below the first row.
                        Color.clear.frame(height: max(160 * s, pageHeight - rowHeight))
                    }
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { pageHeight = $0 }
                // Fixed-size fades, so that they keep their size in a large window: a
                // short one under the search box, and one that ends above the button
                // hints, so that the hints never cover the art.
                .mask(VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 12 * s)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 40 * s)
                    Color.clear.frame(height: 110 * s)
                })
                // Into the space above, so that the fade sits there and not on the first heading.
                .padding(.top, -30 * s)
                // From edge to edge of the window, so that the rows are not cut at the side
                // padding. After the mask: a mask outside the padding would cut them again.
                .padding(.horizontal, -Theme.sidePadding * s)
                .onChange(of: model.storeRow) { _, r in
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(r, anchor: .top) }
                }
                // Back from a game page: the focused row where it was.
                .onAppear { proxy.scrollTo(model.storeRow, anchor: .top) }
            }
        }
    }

    /// The name of the focused tile, under its row: art does not always show it.
    /// Every row keeps the line, so that the rows do not move when the focus does.
    private func caption(_ row: StoreRow, _ r: Int, _ s: CGFloat) -> some View {
        let index = r < model.storeIndex.count ? model.storeIndex[r] : 0
        let focused = model.storeFocus == .rows && model.storeRow == r
        var title = "", detail = ""
        if focused, index < row.items.count {
            let item = row.items[index]
            title = item.title
            detail = model.inLibrary(item.id) ? "In your library"
                : item.gamePass ? "Included with Game Pass" : (item.price ?? "")
        } else if focused, row.hasMore {
            title = "See all"
            detail = "\(row.all.count) games"
        }
        return HStack(spacing: 12 * s) {
            Text(title)
                .font(.system(size: 20 * s, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(detail)
                .font(.system(size: 18 * s))
                .foregroundStyle(Theme.textSecondary)
        }
        .lineLimit(1)
        .frame(height: 26 * s, alignment: .leading)
        .padding(.horizontal, Theme.sidePadding * s)
        .animation(.easeOut(duration: 0.12), value: title)
    }

    /// A scroll view, so that a touchpad scrolls the row smoothly. The row
    /// scrolls just enough to keep the focused tile in view.
    private func tileRow(_ row: StoreRow, _ r: Int, _ s: CGFloat) -> some View {
        let tile: CGFloat = 230 * s, gap: CGFloat = 18 * s
        let side = Theme.sidePadding * s
        let focusedIndex = r < model.storeIndex.count ? model.storeIndex[r] : 0
        // A row of Game Pass games says so in its heading; a badge on every tile repeats it.
        let badgesGamePass = !row.items.allSatisfy(\.gamePass)
        return ScrollViewReader { proxy in
            SnapshotScroll(axis: .horizontal, margin: side) {
                HStack(spacing: gap) {
                    ForEach(Array(row.items.enumerated()), id: \.element.id) { i, item in
                        StoreTile(item: item, inLibrary: model.inLibrary(item.id), score: model.tileScore(for: model.game(item.id) ?? item.asGame),
                                  unplayable: model.isUnplayable(model.game(item.id) ?? item.asGame), scale: s,
                                  badgesGamePass: badgesGamePass)
                            .frame(width: tile, height: tile)
                            .focusFrame(model.storeFocus == .rows && model.storeRow == r && focusedIndex == i, scale: s)
                            .onClick { model.tapStoreTile(row: r, index: i) }
                            .id(i)
                    }
                    if row.hasMore {
                        SeeAllTile(count: row.all.count, scale: s)
                            .frame(width: tile, height: tile)
                            .focusFrame(model.storeFocus == .rows && model.storeRow == r && focusedIndex == row.items.count,
                                        scale: s)
                            .onClick { model.tapStoreTile(row: r, index: row.items.count) }
                            .id(row.items.count)
                    }
                }
                .padding(.vertical, 14 * s)    // Room for the focus ring
            }
            // The first tile lines up with the titles.
            .contentMargins(.horizontal, side, for: .scrollContent)
            .padding(.vertical, -14 * s)
            .onChange(of: focusedIndex) { _, i in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(i) }
            }
            .onAppear { proxy.scrollTo(focusedIndex) }
        }
    }

    @ViewBuilder
    private func results(_ s: CGFloat, width: CGFloat, height: CGFloat) -> some View {
        let c = model.storeColumns, gap: CGFloat = 18 * s
        let tile = (width - gap * CGFloat(c - 1)) / CGFloat(c)
        VStack(alignment: .leading, spacing: 16 * s) {
            if let browse = model.storeBrowse {
                Text(browse.title)
                    .font(.system(size: 24 * s, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(browseLine)
            } else {
                searchLine
            }
        }
        .font(.system(size: 18 * s))
        .foregroundStyle(Theme.textSecondary)
        let row = model.storeResultIndex / c
        let shift = max(0, row - 1)
        // From below the search box and the result count to above the hints.
        let listHeight = max(tile, height - (model.storeBrowse == nil ? 400 : 440) * s)
        // A lazy grid scrolls to the ID of its ForEach element, not to an index.
        let results = model.storeResults
        FocusScroll(focus: model.storeFocus == .results && model.storeResultIndex < results.count
                        ? results[model.storeResultIndex].id : nil, height: listHeight,
                    snapshotShift: CGFloat(shift) * (tile + gap), scale: s) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile), spacing: gap), count: c),
                      alignment: .leading, spacing: gap) {
                ForEach(Array(model.storeResults.enumerated()), id: \.element.id) { i, item in
                    StoreTile(item: item, inLibrary: model.inLibrary(item.id), score: model.tileScore(for: model.game(item.id) ?? item.asGame),
                                  unplayable: model.isUnplayable(model.game(item.id) ?? item.asGame), scale: s,
                              badgesGamePass: !(model.storeBrowse?.items.allSatisfy(\.gamePass) ?? false))
                        .frame(width: tile, height: tile)
                        .focusFrame(model.storeFocus == .results && model.storeResultIndex == i, scale: s)
                        .onClick { model.tapStoreResult(i) }
                        .onAppear { model.storeTileShown(i) }
                }
            }
        }
    }

    /// "120 of 465 games, A to Z" on a "See all" page.
    private var browseLine: String {
        let total = model.storeBrowse?.all.count ?? 0
        let order = model.storeBrowseAlphabetical ? "A to Z" : "in Game Pass order"
        let shown = model.storeResults.count
        // Until every batch has loaded, the count is of the whole list.
        let more = model.storeBrowseNext < total
        var line = model.storeSearch.isEmpty && !more ? "\(shown) games, \(order)"
                                                      : "\(shown) of \(more ? total : model.storeBrowseItems.count) games, \(order)"
        if model.storeBrowseMissing > 0 { line += ". \(model.storeBrowseMissing) could not load." }
        return line
    }

    @ViewBuilder
    private var searchLine: some View {
        Group {
            switch model.storeSearchState {
            case .failed(let message):
                Text("The search failed: \(message)")
            case .ready where model.storeResults.isEmpty:
                Text("No games match \u{201C}\(model.storeSearch)\u{201D}.")
            case .idle:
                Text("Type at least two letters.")
            default:
                Text("\(model.storeResults.count) results")
            }
        }
    }
}

/// The last tile of a Game Pass row: opens every game of the list.
struct SeeAllTile: View {
    let count: Int
    let scale: CGFloat

    var body: some View {
        let s = scale
        VStack(spacing: 10 * s) {
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 40 * s))
            Text("See all")
                .font(.system(size: 22 * s, weight: .semibold))
            Text("\(count) games")
                .font(.system(size: 16 * s))
                .foregroundStyle(Theme.textSecondary)
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.45))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct StoreTile: View {
    let item: StoreItem
    let inLibrary: Bool
    let score: CompatibilityScores.Score?
    let unplayable: Bool
    let scale: CGFloat
    var badgesGamePass = true

    var body: some View {
        let s = scale
        GameArt(game: item.asGame, width: 600)
            .unplayableStyle(unplayable)
            .overlay(alignment: .bottomLeading) {
                if item.tileArt == nil {
                    Text(item.title)
                        .font(.system(size: 18 * s, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 4)
                        .padding(12 * s)
                }
            }
            .overlay(alignment: .topLeading) {
                if let label {
                    Text(label)
                        .font(.system(size: 14 * s, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8 * s)
                        .padding(.vertical, 4 * s)
                        .background(inLibrary || item.gamePass ? Theme.accent : .black.opacity(0.75))
                }
            }
            .overlay(alignment: .topTrailing) {
                if let score { ScoreBadge(score: score, scale: s) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([item.title, label, score.map { "compatibility \($0.number) of 5" },
                                 unplayable ? "iOdus cannot install or stream this game" : nil]
                .compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isButton)
    }

    private var label: String? {
        if inLibrary { return "IN LIBRARY" }
        if item.gamePass { return badgesGamePass ? "GAME PASS" : nil }
        return item.price
    }
}

/// The page of a game that is not in the library: art, facts, description,
/// the xbox.com button, and a strip of the trailer and the screenshots.
struct StoreItemView: View {
    @EnvironmentObject private var model: AppModel
    let item: StoreItem
    let scale: CGFloat

    var body: some View {
        let s = scale
        let details = model.storeDetails[item.id]
        let media = details?.media ?? []
        ZStack(alignment: .bottomLeading) {
            HeroBackground(game: item.asGame)
            VStack(alignment: .leading, spacing: 16 * s) {
                Text(item.title)
                    .font(.system(size: 56 * s, weight: .bold))
                    .lineLimit(2)
                Text([item.publisher, details?.developer].compactMap { $0 }.filter { !$0.isEmpty }
                        .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
                        .joined(separator: " · "))
                    .font(.system(size: 20 * s))
                    .foregroundStyle(Theme.textSecondary)
                if let details, !details.facts.isEmpty {
                    Text(details.facts)
                        .font(.system(size: 18 * s, weight: .medium))
                }
                Text(priceLine)
                    .font(.system(size: 18 * s, weight: .medium))
                    .foregroundStyle(item.gamePass ? Theme.accentBright : Theme.textSecondary)
                if item.noPackage {
                    Label(item.launcher.map { "This game installs with \($0). iOdus cannot install it." }
                              ?? "The Store has no PC package that iOdus can install.", systemImage: "info.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                }
                if let details, !details.description.isEmpty {
                    Text(details.description)
                        .font(.system(size: 18 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(4)
                        .frame(maxWidth: 980 * s, alignment: .leading)
                }
                if let features = details?.features, !features.isEmpty {
                    Color.clear.frame(height: 28 * s).overlay(alignment: .leading) { HStack(spacing: 8 * s) {
                        ForEach(features, id: \.self) { feature in
                            Text(feature)
                                .font(.system(size: 14 * s, weight: .semibold))
                                .padding(.horizontal, 10 * s)
                                .padding(.vertical, 5 * s)
                                .background(.white.opacity(0.12), in: Capsule())
                        }
                    } }
                }
                HStack(spacing: 12 * s) {
                    Image(systemName: "safari")
                    Text("Open on xbox.com")
                }
                .font(.system(size: 20 * s, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 44 * s)
                .frame(height: 60 * s)
                .background(Theme.accent)
                .focusFrame(model.storeItemIndex == 0 && model.storeMedia == nil, scale: s, radius: 4)
                .contentShape(Rectangle())
                .onClick { model.storeItemIndex = 0; model.openOnXbox(item.id) }
                .padding(.top, 6 * s)
                Text("iOdus cannot buy or claim games. A game that you get on xbox.com shows in your library when you start iOdus again.")
                    .font(.system(size: 16 * s))
                    .foregroundStyle(Theme.textSecondary)
                if !media.isEmpty {
                    // The strip is wider than the window. An overlay keeps it out of
                    // the layout, so the page keeps the width of the window.
                    Color.clear
                        .frame(height: 150 * s)
                        .overlay(alignment: .leading) {
                            StoreMediaStrip(media: media, focused: model.storeItemIndex - 1, scale: s)
                        }
                        .padding(.top, 10 * s)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, Theme.sidePadding * s)
            .padding(.bottom, 130 * s)
            if let shown = model.storeMedia, shown < media.count {
                StoreMediaViewer(media: media, index: shown, scale: s) { model.tapStoreMedia($0) }
            }
        }
    }

    private var priceLine: String {
        if item.gamePass { return "Included with Game Pass" }
        if let price = item.price { return price == "Free" ? "Free" : "Price: \(price)" }
        return "Microsoft Store"
    }
}

/// The trailer and the screenshots of a Store page or a game page. A scroll
/// view, so that a touchpad scrolls it smoothly. The controller moves the focus
/// (-1: none), and the strip scrolls to keep the focused picture in view.
struct StoreMediaStrip: View {
    @EnvironmentObject private var model: AppModel
    let media: [StoreMedia]
    let focused: Int
    let scale: CGFloat

    var body: some View {
        let s = scale
        let height: CGFloat = 150 * s, width = height * 16 / 9, gap: CGFloat = 16 * s
        let side = Theme.sidePadding * s
        return ScrollViewReader { proxy in
            SnapshotScroll(axis: .horizontal, margin: side) {
                HStack(spacing: gap) {
                    ForEach(Array(media.enumerated()), id: \.offset) { i, entry in
                        RemoteImage(url: entry.picture.map { ImageStore.sized($0, width: 480) }) {
                            Color.white.opacity(0.08)
                        }
                        .overlay {
                            if case .trailer = entry {
                                Image(systemName: "play.circle.fill")
                                    .font(.system(size: 54 * s))
                                    .foregroundStyle(.white, .black.opacity(0.45))
                            }
                        }
                        .frame(width: width, height: height)
                        .clipped()
                        .focusFrame(model.storeMedia == nil && focused == i, scale: s, radius: 4)
                        .onClick { model.tapStoreMedia(i) }
                        .id(i)
                    }
                }
                .padding(.vertical, 16 * s)    // Room for the focus ring
            }
            // From edge to edge of the window; the first picture lines up with the text.
            .contentMargins(.horizontal, side, for: .scrollContent)
            .padding(.horizontal, -side)
            .frame(height: height + 32 * s)
            .onChange(of: focused) { _, focused in
                guard focused >= 0 else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(focused, anchor: .center) }
            }
        }
    }
}

/// The trailer or a screenshot over the whole window. A touchpad swipe or
/// left and right change the item; B closes the viewer.
struct StoreMediaViewer: View {
    let media: [StoreMedia]
    let index: Int
    let scale: CGFloat
    let onSwipe: (Int) -> Void
    @State private var position: Int?

    var body: some View {
        let s = scale
        ZStack(alignment: .bottom) {
            Color.black
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(media.indices, id: \.self) { i in
                        page(i)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(i)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $position)
            Text("\((position ?? index) + 1) / \(media.count)")
                .font(.system(size: 18 * s, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14 * s)
                .padding(.vertical, 6 * s)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(.bottom, 110 * s)
        }
        .ignoresSafeArea()
        .onAppear { position = index }
        // The controller moves the model; a swipe moves the scroll view.
        .onChange(of: index) { _, index in
            guard position != index else { return }
            withAnimation(.easeOut(duration: 0.3)) { position = index }
        }
        .onChange(of: position) { _, position in
            if let position, position != index { onSwipe(position) }
        }
    }

    @ViewBuilder
    private func page(_ i: Int) -> some View {
        switch media[i] {
        case .trailer(let url, let preview):
            TrailerPage(url: url, preview: preview, playing: (position ?? index) == i, scale: scale)
        case .screenshot(let url):
            // The strip's thumbnail (already loaded) until the full picture arrives.
            RemoteImage(url: ImageStore.sized(url, width: 1920)) {
                RemoteImage(url: ImageStore.sized(url, width: 480)) { Color.black }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
        }
    }
}

/// The Store trailer (HLS) in the system player. It starts at once and stops
/// when the viewer closes or shows another item.
/// AVPlayerView, not SwiftUI's VideoPlayer: naming the AppKit class links AVKit,
/// and without it VideoPlayer aborts in a SwiftPM build (AVKit is not loaded).
struct TrailerPlayer: NSViewRepresentable {
    let url: URL
    var playing = true
    var onFail: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var status: NSKeyValueObservation?
    }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        let item = AVPlayerItem(url: url)
        let onFail = onFail
        // The video server can refuse the stream (for example "Client IP address
        // forbidden"); the player then only shows a crossed-out play button.
        context.coordinator.status = item.observe(\.status) { item, _ in
            if item.status == .failed { DispatchQueue.main.async(execute: onFail) }
        }
        view.player = AVPlayer(playerItem: item)
        return view
    }

    /// Plays while the trailer is the page on screen.
    func updateNSView(_ view: AVPlayerView, context: Context) {
        if playing { view.player?.play() } else { view.player?.pause() }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
    }
}

/// The trailer page of the viewer: the player, or its preview picture and a
/// line that says why it does not play.
private struct TrailerPage: View {
    let url: URL
    let preview: URL?
    let playing: Bool
    let scale: CGFloat
    @State private var failed = false

    var body: some View {
        if failed {
            ZStack {
                RemoteImage(url: preview.map { ImageStore.sized($0, width: 1920) }) { Color.black }
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .opacity(0.35)
                Label("The trailer could not load. Microsoft's video server did not send it.",
                      systemImage: "play.slash")
                    .font(.system(size: 22 * scale, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24 * scale)
                    .padding(.vertical, 14 * scale)
                    .background(.black.opacity(0.6), in: Capsule())
            }
        } else {
            TrailerPlayer(url: url, playing: playing) { failed = true }
        }
    }
}

extension StoreItem {
    /// A Game value, so that the art views can show a Store item.
    var asGame: Game {
        Game(id: id, title: title, publisher: publisher, tileArt: tileArt, heroArt: heroArt,
             access: gamePass ? .gamePass : .owned, launcher: launcher, noPackage: noPackage)
    }
}
