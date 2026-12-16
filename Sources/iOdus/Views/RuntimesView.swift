import SwiftUI

/// The runtimes. From Settings (no game): A sets the default, X prepares a
/// runtime again. From a game page: A sets the runtime of the game.
struct RuntimesView: View {
    @EnvironmentObject private var model: AppModel
    let gameID: Game.ID?
    let scale: CGFloat

    var body: some View {
        let s = scale
        let game = gameID.flatMap { model.game($0) }
        VStack(alignment: .leading, spacing: 14 * s) {
            HStack(alignment: .firstTextBaseline, spacing: 20 * s) {
                Text(game == nil ? "Game runtimes" : "Runtime")
                    .font(.system(size: 40 * s, weight: .semibold))
                if let game {
                    Text(game.title).font(.system(size: 20 * s)).foregroundStyle(Theme.textSecondary)
                }
            }
            Text(game == nil
                 ? "The default runtime starts games that have no runtime of their own. Each runtime has its own Wine prefix."
                 : "Each runtime has its own Wine prefix. The game gets its cloud save at the first start on a new runtime.")
                .font(.system(size: 18 * s))
                .foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 10 * s)
            // The top box: the technology. The box below: its runtimes.
            RuntimeFamilyBox(selected: model.runtimeFamily, focused: model.runtimeIndex == -1, scale: s,
                             score: { family in gameID.flatMap { model.bestScore(for: $0, family: family)?.score } }) { family in
                model.selectRuntimeFamily(family)
            }
            Text(model.runtimeFamily.detail)
                .font(.system(size: 17 * s))
                .foregroundStyle(Theme.textSecondary)
                .padding(.bottom, 16 * s)
            let rows = model.runtimeRows(for: gameID)
            let inUse = model.runtimeRowInUse(for: gameID)
            VStack(alignment: .leading, spacing: 10 * s) {
                ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                    // "Use the default" stands apart from the runtimes, as the Game settings groups do.
                    if i == 1, rows.first == .useDefault { Spacer().frame(height: 14 * s) }
                    RuntimeRowView(row: row, defaultRuntime: model.defaultRuntime(for: gameID), selected: i == inUse,
                                   download: model.runtimeDownload, update: model.runtimeRowUpdate(row, for: gameID),
                                   release: rowRelease(row), startUpdate: { model.tapRuntimeUpdate(i) }, scale: s,
                                   showsScore: gameID != nil, score: gameID.flatMap { model.runtimeScore(row, for: $0) })
                        .focusFrame(model.runtimeIndex == i, scale: s)
                        .contentShape(Rectangle())
                        .onClick { model.tapRuntime(i) }
                }
                if !rows.contains(where: { $0.family != nil }) {
                    if !rows.isEmpty { Spacer().frame(height: 14 * s) }
                    HStack(spacing: 24 * s) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 26 * s))
                            .frame(width: 56 * s)
                        Text(emptyText)
                            .font(.system(size: 18 * s))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 22 * s)
                    .padding(.vertical, 12 * s)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: (game == nil ? 1100 : 1400) * s, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.sidePadding * s)
        .padding(.top, 150 * s)
        .background(
            LinearGradient(colors: [Color(white: 0.10), Theme.background], startPoint: .top, endPoint: .bottom)
        )
    }

    /// Why the shown technology has no runtime.
    private var emptyText: String {
        guard model.runtimeFamily == .fex else { return "No runtime of this kind is available on this Mac." }
        let macOS = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        if let minimum = RuntimeDownload.highballArm64.minimumMacOS, macOS < minimum {
            return "The FEX runtimes need macOS \(minimum) or later. This Mac has macOS \(macOS)."
        }
        if GameRuntime.signedLoader == nil {
            return "This copy of iOdus has no signed Wine loader, so it cannot run the FEX runtimes."
        }
        return "No FEX runtime is installed. Download one in Settings > Runtimes."
    }

    /// The release of an installed runtime, or nil.
    private func rowRelease(_ row: RuntimeRow) -> Int? {
        if case .installed(let runtime) = row { return model.installedRelease(runtime.id) }
        return nil
    }
}

struct RuntimeRowView: View {
    let row: RuntimeRow
    let defaultRuntime: GameRuntime
    let selected: Bool
    let download: RuntimeDownloadState?
    let update: RuntimeDownload?        // A newer release of an installed runtime
    let release: Int?                   // The installed release
    let startUpdate: () -> Void
    let scale: CGFloat
    var showsScore = false              // On a game page: how well the game runs with this runtime
    var score: CompatibilityScores.Score?

    var body: some View {
        let s = scale
        HStack(spacing: 24 * s) {
            Image(systemName: symbol)
                .font(.system(size: 30 * s))
                .frame(width: 56 * s)
                .foregroundStyle(selected ? Theme.accentBright : Theme.textSecondary)
            VStack(alignment: .leading, spacing: 6 * s) {
                Text(title)
                    .font(.system(size: 24 * s, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 18 * s))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            if showsScore { scoreView(s) }
            HStack(spacing: 24 * s) {
                if update != nil, !isDownloading {
                    Text("Update")
                        .font(.system(size: 18 * s, weight: .medium))
                        .padding(.horizontal, 18 * s)
                        .padding(.vertical, 8 * s)
                        .background(Theme.accent.opacity(0.85))
                        .contentShape(Rectangle())
                        .onClick(perform: startUpdate)
                }
                if selected {
                    Label("In use", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 18 * s, weight: .medium))
                        .foregroundStyle(Theme.accentBright)
                } else if case .available = row, !isDownloading {
                    Text("Download")
                        .font(.system(size: 18 * s, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            // The scores of all rows are in one column.
            .frame(width: showsScore ? 110 * s : nil, alignment: .trailing)
        }
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 14 * s)
        .background(Theme.tile.opacity(0.9))
    }

    private func scoreView(_ s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            StarsView(score: score?.score, size: 20 * s)
            Text(score.map { "\($0.meaning) · \($0.reports)" } ?? "No reports yet")
                .font(.system(size: 16 * s))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .frame(width: 290 * s, alignment: .leading)
    }

    private var isDownloading: Bool {
        switch row {
        case .useDefault: return false
        case .installed(let runtime): return download?.id == runtime.id
        case .available(let d): return download?.id == d.id
        }
    }

    private var progressText: String? {
        guard isDownloading, let state = download else { return nil }
        if state.installing { return "Checking and installing…" }
        let percent = state.total > 0 ? Int(Double(state.done) / Double(state.total) * 100) : 0
        return "Downloading \(Bytes.text(state.done)) of \(Bytes.text(state.total)) · \(percent)%"
    }

    private var symbol: String {
        switch row {
        case .useDefault: return "arrow.uturn.backward"
        case .installed: return "cpu"
        case .available: return "arrow.down.circle"
        }
    }

    private var title: String {
        switch row {
        case .useDefault: return "Use the default"
        case .installed(let runtime): return runtime.displayName
        case .available(let d): return d.displayName
        }
    }

    private var detail: String {
        switch row {
        case .useDefault:
            return "Now: \(defaultRuntime.displayName)"
        case .installed(let runtime):
            if let progressText { return progressText }
            if let update {
                return "Release \(update.release) is available (installed: \(release ?? 0)) · \(Bytes.text(update.downloadBytes)) download"
            }
            if let problem = runtime.problem { return problem }
            return (runtime.isPrepared ? "Prefix ready" : "The prefix is prepared at the first game start")
        case .available(let d):
            if let progressText { return progressText }
            let what = "Wine \(d.wineVersion) · Not installed"
            if let fex = d.fex {
                return "\(what) · \(Bytes.text(fex.archives.reduce(0) { $0 + $1.size })) download · native Apple silicon, beta"
            }
            if let package = d.d3dmetal {
                return "\(what) · \(Bytes.text(d.size + package.size)) download · with Apple's D3DMetal \(package.version)"
            }
            return "\(what) · \(Bytes.text(d.size)) download · uses D3DMetal from your Game Porting Toolkit"
        }
    }
}

/// The technology choice at the top of the runtimes page: two parts side by side.
/// Left and right (or a click) switch it; the list below shows that technology.
struct RuntimeFamilyBox: View {
    let selected: RuntimeFamily
    let focused: Bool
    let scale: CGFloat
    /// The best score of the game with this technology. Nil: no reports, or no game.
    let score: (RuntimeFamily) -> Double?
    let choose: (RuntimeFamily) -> Void

    var body: some View {
        let s = scale
        HStack(spacing: 0) {
            ForEach(RuntimeFamily.allCases, id: \.self) { family in
                let on = family == selected
                HStack(spacing: 16 * s) {
                    Text(family.title)
                        .font(.system(size: 20 * s, weight: on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.textPrimary : Theme.textSecondary)
                    // The selected tab is green, so its stars are white.
                    if let score = score(family) { StarsView(score: score, size: 16 * s, color: on ? .white : nil) }
                }
                    .frame(maxWidth: .infinity)
                    .frame(height: 56 * s)
                    .background(on ? Theme.accent.opacity(0.85) : Color.clear)
                    .contentShape(Rectangle())
                    .onClick { choose(family) }
            }
        }
        .background(Theme.tile.opacity(0.9))
        .focusFrame(focused, scale: s)
    }
}
