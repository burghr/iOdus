import SwiftUI

/// The folders for game installs: A chooses the folder for new games, X removes one from the list.
struct GameFoldersView: View {
    @EnvironmentObject private var model: AppModel
    let scale: CGFloat

    var body: some View {
        let s = scale
        GeometryReader { geo in
            VStack(alignment: .leading, spacing: 14 * s) {
                Text("Game folders")
                    .font(.system(size: 40 * s, weight: .semibold))
                Text("You can also choose the folder when you install a game. Installed games stay where they are.")
                    .font(.system(size: 18 * s))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.bottom, 10 * s)
                list(s, height: geo.size.height)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: 1100 * s, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.sidePadding * s)
            .padding(.top, 150 * s)
        }
        .background(
            LinearGradient(colors: [Color(white: 0.10), Theme.background], startPoint: .top, endPoint: .bottom)
        )
    }

    private func list(_ s: CGFloat, height: CGFloat) -> some View {
        let rowHeight: CGFloat = 86 * s, gap: CGFloat = 10 * s
        let listHeight = max(rowHeight, height - 420 * s)
        let visible = max(1, Int(listHeight / (rowHeight + gap)))
        let shift = max(0, model.gameFolderIndex - visible + 1)
        let folders = model.downloads.folders
        return FocusScroll(focus: model.gameFolderIndex, height: listHeight,
                           snapshotShift: CGFloat(shift) * (rowHeight + gap), scale: s) {
            VStack(alignment: .leading, spacing: gap) {
                ForEach(Array(folders.enumerated()), id: \.element) { i, folder in
                    row(i, symbol: "folder", title: AppModel.shortPath(folder.path), detail: model.gameFolderSpace(folder),
                        isDefault: folder == model.downloads.installRoot, s)
                        .frame(height: rowHeight)
                }
                row(folders.count, symbol: "plus", title: "Add a folder", detail: "It can be on another drive.", isDefault: false, s)
                    .frame(height: rowHeight)
            }
        }
    }

    private func row(_ index: Int, symbol: String, title: String, detail: String, isDefault: Bool, _ s: CGFloat) -> some View {
        HStack(spacing: 24 * s) {
            Image(systemName: symbol)
                .font(.system(size: 30 * s))
                .frame(width: 56 * s)
                .foregroundStyle(Theme.textSecondary)
            VStack(alignment: .leading, spacing: 6 * s) {
                Text(title)
                    .font(.system(size: 24 * s, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(detail)
                    .font(.system(size: 18 * s))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer(minLength: 0)
            if isDefault {
                Label("New games", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 20 * s, weight: .medium))
                    .foregroundStyle(Theme.accentBright)
            }
        }
        .padding(.horizontal, 22 * s)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.tile, in: RoundedRectangle(cornerRadius: 4 * s))
        .focusFrame(model.gameFolderIndex == index, scale: s)
        .contentShape(Rectangle())
        .onTapGesture { model.tapGameFolder(index) }
        .scrollAnchor(index)
    }
}
