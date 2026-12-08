import SwiftUI

/// The second page of Compatibility: each change of iOdus for the game, the reason, and the recipe.
struct CompatibilityChangesView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        let report = model.compatibilityReport(for: game)
        let sourceRow = report.sections.count
        CompatibilityPage(title: "What iOdus changes", game: game, focus: model.changesIndex, scale: s) {
            VStack(alignment: .leading, spacing: 14 * s) {
                ForEach(Array(report.sections.enumerated()), id: \.offset) { index, section in
                    sectionView(section, s)
                        .focusFrame(model.changesIndex == index, scale: s)
                        .id(index)
                        .contentShape(Rectangle())
                        .onTapGesture { model.changesIndex = index }
                }
                if GameCompat.recipe(game.id) != nil {
                    CompatibilityActionRow(symbol: "arrow.up.right.square", title: "Open the recipe file on GitHub",
                                           detail: "compat/games.json: every recipe, with the reason for each change.", scale: s)
                        .focusFrame(model.changesIndex == sourceRow, scale: s)
                        .id(sourceRow)
                        .onTapGesture {
                            model.changesIndex = sourceRow
                            model.confirm()
                        }
                }
            }
        }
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
}
