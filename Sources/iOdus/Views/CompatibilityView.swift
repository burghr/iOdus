import SwiftUI

/// The Compatibility page of a game: the scores of the players, what the player must know
/// and do, and the rows that open the report and the changes of iOdus.
struct CompatibilityView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        let rows = model.compatibilityRows(for: game)
        let focus = max(0, min(model.compatibilityIndex, rows.count - 1))
        let tasks = rows.filter { if case .task = $0 { true } else { false } }
        CompatibilityPage(title: "Compatibility", game: game, focus: focus, scale: s) {
            VStack(alignment: .leading, spacing: 30 * s) {
                group("How it runs", s) { scores(s) }
                if let note = GameCompat.note(for: game.id) {
                    group("What you need to know", s) {
                        Text(note)
                            .font(.system(size: 20 * s))
                            .lineSpacing(4 * s)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !tasks.isEmpty {
                    group("To do", s) { list(tasks, offset: 0, focus: focus, s) }
                }
                list(Array(rows.dropFirst(tasks.count)), offset: tasks.count, focus: focus, s)
            }
        }
    }

    private func group(_ title: String, _ s: CGFloat, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12 * s) {
            Text(title)
                .font(.system(size: 18 * s, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            content()
        }
    }

    private func scores(_ s: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(model.runtimeScores(for: game).enumerated()), id: \.element.id) { index, item in
                if index > 0 { Rectangle().fill(.white.opacity(0.08)).frame(height: 1) }
                HStack(spacing: 20 * s) {
                    Text(item.score?.text ?? "–")
                        .font(.system(size: 26 * s, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(item.score == nil ? Theme.textSecondary : .black)
                        .frame(width: 64 * s, height: 48 * s)
                        .background(color(item.score), in: RoundedRectangle(cornerRadius: 8 * s))
                    VStack(alignment: .leading, spacing: 4 * s) {
                        Text(item.score?.meaning ?? "No reports yet")
                            .font(.system(size: 21 * s, weight: .semibold))
                        Text(item.name + (item.inUse ? " · in use for this game" : ""))
                            .font(.system(size: 17 * s))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if let count = item.score?.count {
                        Text(count == 1 ? "1 report" : "\(count) reports")
                            .font(.system(size: 17 * s))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                .padding(.vertical, 14 * s)
            }
        }
        .padding(.horizontal, 22 * s)
        .background(Theme.tile.opacity(0.9))
    }

    private func color(_ score: CompatibilityScores.Score?) -> Color {
        guard let score else { return .black.opacity(0.35) }
        return score.score >= 4 ? Theme.buttonA : score.score >= 3 ? Theme.buttonY : Theme.buttonB
    }

    private func list(_ rows: [CompatibilityRow], offset: Int, focus: Int, _ s: CGFloat) -> some View {
        VStack(spacing: 14 * s) {
            ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                rowView(row, s)
                    .focusFrame(focus == index + offset, scale: s)
                    .id(index + offset)
                    .onTapGesture {
                        model.compatibilityIndex = index + offset
                        model.confirm()
                    }
            }
        }
    }

    private func rowView(_ row: CompatibilityRow, _ s: CGFloat) -> CompatibilityActionRow {
        switch row {
        case .task(.downloadRuntime(_, let name)):
            .init(symbol: "arrow.down.circle", title: "Download \(name)", detail: "The game needs this runtime.", scale: s)
        case .task(.chooseRuntime(_, let name)):
            .init(symbol: "cpu", title: "Use \(name)", detail: "The game needs this runtime, but another one is in use.", scale: s)
        case .task(.antiCheat):
            .init(symbol: "shield.slash", title: "Turn on \"Play without Easy Anti-Cheat\"",
                  detail: "Easy Anti-Cheat does not run on a Mac. \(GameConfig.antiCheatWarning)", scale: s)
        case .report:
            .init(symbol: "star.bubble", title: "Report how it runs", scale: s)
        case .changes(let count):
            .init(symbol: "wrench.and.screwdriver", title: "What iOdus changes for this game",
                  value: count == 1 ? "1 change" : "\(count) changes", scale: s)
        }
    }
}

/// The title and the scroll area of the two Compatibility pages. The row with the ID `focus` stays visible.
struct CompatibilityPage<Content: View>: View {
    let title: String
    let game: Game
    let focus: Int
    let scale: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let s = scale
        VStack(alignment: .leading, spacing: 16 * s) {
            HStack(alignment: .firstTextBaseline, spacing: 20 * s) {
                Text(title)
                    .font(.system(size: 40 * s, weight: .semibold))
                Text(game.title)
                    .font(.system(size: 20 * s))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    content
                        // Room for the focus frame, which draws outside a row.
                        .padding(.horizontal, 44 * s)
                        .padding(.vertical, 14 * s)
                        .padding(.bottom, 100 * s)
                        .id("page")
                }
                .padding(.horizontal, -44 * s)
                .onChange(of: focus) { _, focus in
                    withAnimation(.easeOut(duration: 0.25)) {
                        // The first row shows the text above it too.
                        if focus == 0 { proxy.scrollTo("page", anchor: .top) } else { proxy.scrollTo(focus, anchor: .center) }
                    }
                }
            }
        }
        .frame(maxWidth: 1100 * s, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.sidePadding * s)
        .padding(.top, 150 * s)
        .foregroundStyle(Theme.textPrimary)
        .background(
            LinearGradient(colors: [Color(white: 0.10), Theme.background], startPoint: .top, endPoint: .bottom)
        )
    }
}

struct CompatibilityActionRow: View {
    let symbol: String
    let title: String
    var detail: String?
    var value: String?
    let scale: CGFloat

    var body: some View {
        let s = scale
        HStack(spacing: 20 * s) {
            Image(systemName: symbol)
                .font(.system(size: 24 * s))
                .frame(width: 40 * s)
                .foregroundStyle(Theme.textSecondary)
            VStack(alignment: .leading, spacing: 4 * s) {
                Text(title)
                    .font(.system(size: 21 * s, weight: .semibold))
                if let detail {
                    Text(detail)
                        .font(.system(size: 17 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if let value {
                Text(value)
                    .font(.system(size: 17 * s))
                    .foregroundStyle(Theme.textSecondary)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 17 * s, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 18 * s)
        .background(Theme.tile.opacity(0.9))
        .contentShape(Rectangle())
    }
}
