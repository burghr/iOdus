import SwiftUI

/// The Compatibility page of a game: the player's report, its recipe, and what iOdus does for it, in words.
struct CompatibilityView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        let report = model.compatibilityReport(for: game)
        let rows = model.compatibilityRows(for: game)
        VStack(alignment: .leading, spacing: 10 * s) {
            HStack(alignment: .firstTextBaseline, spacing: 20 * s) {
                Text("Compatibility")
                    .font(.system(size: 40 * s, weight: .semibold))
                Text(game.title)
                    .font(.system(size: 20 * s))
                    .foregroundStyle(Theme.textSecondary)
            }
            Text(GameCompat.recipe(game.id) == nil
                 ? "This game has no recipe. iOdus starts it with the standard settings."
                 : "What iOdus changes so that this game runs on a Mac. The recipe comes from the iOdus repository.")
                .font(.system(size: 18 * s))
                .foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 6 * s)
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14 * s) {
                    ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                        rowView(row, report, s)
                            .focusFrame(model.compatibilityIndex == index, scale: s)
                            .id(index)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.compatibilityIndex = index
                                model.confirm()
                            }
                    }
                }
                // Room for the focus frame, which draws outside a section.
                .padding(.horizontal, 44 * s)
                .padding(.vertical, 14 * s)
                .padding(.bottom, 100 * s)
            }
            .padding(.horizontal, -44 * s)
            .onChange(of: model.compatibilityIndex) { _, index in
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(index, anchor: .center) }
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

    private func sectionView(_ section: CompatibilityReport.Section, _ s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12 * s) {
            Text(section.title)
                .font(.system(size: 18 * s, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
            if let text = section.text {
                Text(text)
                    .font(.system(size: section.title == "Technical details" ? 16 * s : 20 * s,
                                  design: section.title == "Technical details" ? .monospaced : .default))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(section.lines, id: \.self) { line in
                HStack(alignment: .top, spacing: 20 * s) {
                    Image(systemName: line.symbol)
                        .font(.system(size: 24 * s))
                        .frame(width: 40 * s)
                        .foregroundStyle(Theme.textSecondary)
                    VStack(alignment: .leading, spacing: 4 * s) {
                        Text(line.title)
                            .font(.system(size: 21 * s, weight: .semibold))
                        if let detail = line.detail {
                            Text(detail)
                                .font(.system(size: 17 * s))
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    if let value = line.value {
                        Text(value)
                            .font(.system(size: 17 * s, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 16 * s)
        .background(Theme.tile.opacity(0.9))
    }

    @ViewBuilder
    private func rowView(_ row: CompatibilityRow, _ report: CompatibilityReport, _ s: CGFloat) -> some View {
        switch row {
        case .report:
            actionRow("star.bubble", "Report how it runs", "Give this game a score from 1 to 5, to help other players.", s)
        case .section(let index):
            if report.sections.indices.contains(index) { sectionView(report.sections[index], s) }
        case .source:
            actionRow("arrow.up.right.square", "Open the recipe file on GitHub",
                      "compat/games.json: every recipe, with the reason for each change.", s)
        }
    }

    private func actionRow(_ symbol: String, _ title: String, _ detail: String, _ s: CGFloat) -> some View {
        HStack(spacing: 20 * s) {
            Image(systemName: symbol)
                .font(.system(size: 24 * s))
                .frame(width: 40 * s)
                .foregroundStyle(Theme.textSecondary)
            VStack(alignment: .leading, spacing: 4 * s) {
                Text(title)
                    .font(.system(size: 21 * s, weight: .semibold))
                Text(detail)
                    .font(.system(size: 17 * s))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 16 * s)
        .background(Theme.tile.opacity(0.9))
    }
}
