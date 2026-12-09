import SwiftUI

/// The game page: full art, the title, and a row of actions.
struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        let details = model.storeDetails[game.id]
        let media = details?.media ?? []
        ZStack(alignment: .bottomLeading) {
            HeroBackground(game: game)
            VStack(alignment: .leading, spacing: 18 * s) {
                Text(game.title)
                    .font(.system(size: 64 * s, weight: .bold))
                Text(game.publisher)
                    .font(.system(size: 22 * s))
                    .foregroundStyle(Theme.textSecondary)
                HStack(spacing: 22 * s) {
                    Text(game.access == .gamePass ? "Included with Game Pass" : "Owned")
                        .foregroundStyle(game.access == .gamePass ? Theme.accentBright : Theme.textSecondary)
                    if let played = game.lastPlayed {
                        Text("Last played \(Self.relative(played))")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if game.installState == .installed, let lease = model.offlineLease(for: game) {
                        Label(lease.text, systemImage: "wifi.slash")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    if game.installState == .installed {
                        if let update = model.availableUpdate(for: game) {
                            Label("Update available: \(update.version)", systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(Theme.accentBright)
                        } else if let version = model.installedVersions[game.id] {
                            Text("Version \(version)")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                    if let score = game.gamerscore {
                        HStack(spacing: 6 * s) {
                            GamerscoreMark(size: 18 * s)
                            Text("\(score.current) / \(score.total)")
                                .monospacedDigit()
                        }
                        .foregroundStyle(Theme.textSecondary)
                    }
                }
                .font(.system(size: 18 * s, weight: .medium))
                if let details, !details.facts.isEmpty {
                    Text(details.facts)
                        .font(.system(size: 18 * s, weight: .medium))
                }
                if let details, !details.description.isEmpty {
                    Text(details.description)
                        .font(.system(size: 18 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(3)
                        .frame(maxWidth: 980 * s, alignment: .leading)
                }
                if game.installState == .installed, let line = saveLine {
                    Label(line.text, systemImage: line.symbol)
                        .font(.system(size: 18 * s, weight: .medium))
                        .foregroundStyle(line.color)
                }
                Spacer().frame(height: 20 * s - 18 * s)
                actionRow(s)
                    .zIndex(1)      // The open menu covers the text under the buttons.
                if game.installState == .notInstalled, let details, details.upcoming, let date = details.releaseText {
                    Label("\(game.title) comes out on \(date). You can install it then.",
                          systemImage: "calendar")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                } else if let launcher = game.launcher, game.installState == .notInstalled {
                    Label("This game installs with \(launcher). iOdus cannot install it.",
                          systemImage: "info.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                } else if game.noPackage, game.installState == .notInstalled {
                    Label("The Store has no PC package that iOdus can install.", systemImage: "info.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if game.installState == .installed, let stub = model.gameStub(game) {
                    Label(stub.note(for: game.title), systemImage: "exclamationmark.triangle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if let note = GameCompat.note(for: game.id) {
                    Label(note, systemImage: "info.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if let note = model.runtimeNote(for: game) {
                    Label(note, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if let note = model.runtimeUpdateNote(for: game) {
                    Label(note, systemImage: "arrow.down.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if game.installState == .installed && model.isUnityGame(game) {
                    Label("Use Borderless in the game settings. Exclusive full screen is not stable with D3DMetal.",
                          systemImage: "info.circle")
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.top, 8 * s)
                }
                if case .downloading(let p) = game.installState {
                    VStack(alignment: .leading, spacing: 8 * s) {
                        Text("\(model.downloads.task(game.id)?.phase ?? "Downloading") · \(Int(p * 100))%")
                            .font(.system(size: 18 * s))
                            .foregroundStyle(Theme.textSecondary)
                        ProgressStrip(progress: p, scale: s)
                            .frame(width: 520 * s)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 12 * s)
                }
                if !media.isEmpty {
                    // An overlay keeps the strip, wider than the window, out of the layout.
                    Color.clear
                        .frame(height: 150 * s)
                        .overlay(alignment: .leading) {
                            StoreMediaStrip(media: media, focused: model.detailMediaIndex ?? -1, scale: s)
                        }
                        .padding(.top, 10 * s)
                }
            }
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, Theme.sidePadding * s)
            .padding(.bottom, (media.isEmpty ? 170 : 130) * s)
            if let shown = model.storeMedia, shown < media.count {
                StoreMediaViewer(media: media, index: shown, scale: s) { model.tapStoreMedia($0) }
            }
        }
    }

    /// The cloud save line: the state from the local save folders of the runtime.
    private var saveLine: (text: String, symbol: String, color: Color)? {
        let status = model.cloudSaveStatus(for: game)
        let playing = model.playState.gameID == game.id
        switch status {
        case .noSaves:
            return ("No cloud saves from iOdus yet", "icloud", Theme.textSecondary)
        case .synced(let date):
            return ("Cloud saves synced" + (date.map { " · \(Self.moment($0))" } ?? ""),
                    "checkmark.icloud", Theme.accentBright)
        case .conflict:
            return ("Save conflict · choose a save when you press Play", "exclamationmark.icloud.fill",
                    Color(red: 1.0, green: 0.6, blue: 0.2))
        case .waiting:
            if playing { return ("Cloud saves upload while you play", "arrow.triangle.2.circlepath.icloud", Theme.accentBright) }
            if model.uploadingSaves == game.id {
                return ("Uploading the save…", "arrow.triangle.2.circlepath.icloud", Theme.accentBright)
            }
            return ("Saves not uploaded yet · they upload at the next start", "exclamationmark.icloud",
                    Color(red: 1.0, green: 0.75, blue: 0.25))
        case nil:
            return nil
        }
    }

    static func moment(_ date: Date, now: Date = Date()) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let day = relative(date, now: now)
        return day == "today" || day == "yesterday" ? "\(day) \(time)" : day
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today" }
        if calendar.isDateInYesterday(date) { return "yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                           to: calendar.startOfDay(for: now)).day ?? 0
        if days > 0 && days < 30 { return "\(days) days ago" }
        return "on " + date.formatted(date: .abbreviated, time: .omitted)
    }

    private func actionRow(_ s: CGFloat) -> some View {
        let actions = model.detailActions(for: game)
        // Play or Install and its arrow are one button with two parts.
        let split = actions.firstIndex(of: .playMenu)
        return HStack(spacing: 16 * s) {
            ForEach(Array(actions.enumerated()), id: \.element) { i, action in
                if action == .primary, let split {
                    HStack(spacing: 0) {
                        buttonLabel(action, index: i, s)
                        Rectangle().fill(.black.opacity(0.35)).frame(width: 2 * s, height: 60 * s)
                        menuArrow(index: split, s)
                    }
                    // One frame for both parts. The arrow is white while it has the focus.
                    .focusFrame(isFocused(i) || isFocused(split), scale: s, radius: 4)
                    .overlay(alignment: .topLeading) {
                        if let focus = model.playMenuIndex { playMenu(focus: focus, s).offset(y: 74 * s) }
                    }
                    .zIndex(1)
                } else if action != .playMenu {
                    actionButton(action, index: i, s)
                }
            }
        }
    }

    private func menuArrow(index: Int, _ s: CGFloat) -> some View {
        Image(systemName: DetailAction.playMenu.symbol(for: game))
            .font(.system(size: 18 * s, weight: .bold))
            .foregroundStyle(isFocused(index) ? Color.black : .white)
            .frame(width: 52 * s, height: 60 * s)
            .background(isFocused(index) ? Color.white : Theme.accent)
            .contentShape(Rectangle())
            .onTapGesture { model.tapDetail(index) }
            .accessibilityLabel(DetailAction.playMenu.title(for: game))
    }

    private func playMenu(focus: Int, _ s: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(AppModel.playMenuActions.enumerated()), id: \.element) { i, action in
                HStack(spacing: 14 * s) {
                    Image(systemName: action.symbol(for: game, play: model.playState)).frame(width: 28 * s)
                    Text(action.title(for: game, play: model.playState))
                    Spacer(minLength: 0)
                }
                .font(.system(size: 20 * s, weight: .semibold))
                .foregroundStyle(i == focus ? Color.black : .white)
                .padding(.horizontal, 18 * s)
                .frame(width: 260 * s, height: 54 * s)
                .background(i == focus ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 4 * s))
                .contentShape(Rectangle())
                .onTapGesture { model.tapPlayMenu(i) }
            }
        }
        .padding(6 * s)
        .background(Theme.tile, in: RoundedRectangle(cornerRadius: 8 * s))
        .overlay(RoundedRectangle(cornerRadius: 8 * s).strokeBorder(.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 18 * s, y: 8 * s)
        .fixedSize()
    }

    private func isFocused(_ index: Int) -> Bool {
        model.detailIndex == index && model.detailMediaIndex == nil && model.playMenuIndex == nil
    }

    private func actionButton(_ action: DetailAction, index: Int, _ s: CGFloat) -> some View {
        buttonLabel(action, index: index, s)
            .focusFrame(isFocused(index), scale: s, radius: 4)
    }

    /// A button without its focus frame.
    private func buttonLabel(_ action: DetailAction, index: Int, _ s: CGFloat) -> some View {
        let focused = isFocused(index)
        // The first way to play is green: Play or Install, or Stream for a game that iOdus cannot install.
        let primary = action == .primary || action == .stream
        return HStack(spacing: 12 * s) {
            Image(systemName: action.symbol(for: game, play: model.playState))
            Text(action.title(for: game, play: model.playState))
            if action == .compatibility, let score = model.bestScore(for: game.id) {
                // The focused button is white: black stars have more contrast there.
                StarsView(score: score.score, size: 17 * s, color: focused ? .black : nil)
            }
        }
        .font(.system(size: 20 * s, weight: .semibold))
        .foregroundStyle(focused && !primary ? Color.black : .white)
        .padding(.horizontal, primary ? 44 * s : 26 * s)
        .frame(height: 60 * s)
        .background(primary ? Theme.accent : (focused ? Color.white : Theme.tile.opacity(0.9)))
        .contentShape(Rectangle())
        .onTapGesture { model.tapDetail(index) }
    }
}
