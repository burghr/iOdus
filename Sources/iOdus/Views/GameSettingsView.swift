import AppKit
import SwiftUI

/// The settings of one game, with the layout of the Settings page: the categories on
/// the left, the rows of the selected category on the right. The changes apply at the
/// next start of the game.
struct GameSettingsView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    let scale: CGFloat

    var body: some View {
        let s = scale
        VStack(alignment: .leading, spacing: 24 * s) {
            HStack(alignment: .firstTextBaseline, spacing: 20 * s) {
                Text("Game settings")
                    .font(.system(size: 40 * s, weight: .semibold))
                Text(game.title)
                    .font(.system(size: 20 * s))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }
            HStack(alignment: .top, spacing: 48 * s) {
                SettingsTabList(tabs: GameSettingsCategory.allCases, selected: model.gameSettingsCategory,
                                focused: model.gameSettingsFocus == .categories, scale: s) { model.tapGameSettingsCategory($0) }
                VStack(alignment: .leading, spacing: 10 * s) {
                    ForEach(Array(model.gameSettingsRows(game, in: model.gameSettingsCategory).enumerated()), id: \.element) { index, row in
                        rowView(row, s)
                            .focusFrame(model.focusedGameSettingsRow == row, scale: s)
                            .opacity(model.gameSettingsFocus == .rows ? 1 : 0.75)
                            .contentShape(Rectangle())
                            .onTapGesture { model.tapGameSettings(index) }
                    }
                    if model.gameSettingsCategory != .files {
                        Text("These settings are for this game only. Changes apply at the next start of the game.")
                            .font(.system(size: 18 * s))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.top, 10 * s)
                    }
                }
                .frame(maxWidth: 1000 * s, alignment: .leading)
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(Theme.textPrimary)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, Theme.sidePadding * s)
        .padding(.top, 150 * s)
        .background(
            LinearGradient(colors: [Color(white: 0.10), Theme.background], startPoint: .top, endPoint: .bottom)
        )
    }

    private func rowView(_ row: GameSettingsRow, _ s: CGFloat) -> some View {
        let options = model.gameOptions.options(game.id)
        let (symbol, title, detail, value) = content(row, options)
        return HStack(spacing: 24 * s) {
            Image(systemName: symbol)
                .font(.system(size: 30 * s))
                .frame(width: 56 * s)
                .foregroundStyle(row == .uninstall ? Theme.buttonB : Theme.textSecondary)
            VStack(alignment: .leading, spacing: 6 * s) {
                Text(title)
                    .font(.system(size: 24 * s, weight: .semibold))
                ForEach(detail, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 18 * s))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            if row == .retina {
                SwitchView(on: options.retina, scale: s)
            } else if row == .dlss {
                SwitchView(on: GameOptions.wantsDLSS(options.dlss, recipe: GameCompat.environment(for: game.id)["D3DM_ENABLE_METALFX"]),
                           scale: s)
            } else if row == .antiCheat {
                SwitchView(on: options.withoutAntiCheat == true, scale: s)
            } else if let value {
                Text(value)
                    .font(.system(size: 18 * s, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(.horizontal, 22 * s)
        .padding(.vertical, 10 * s)
        .background(Theme.tile.opacity(0.9))
        // A row whose work runs now is dimmed; its action does nothing until the work is done.
        .opacity(row == .resetDisplay && model.resettingDisplay == game.id ? 0.5 : 1)
    }

    private func content(_ row: GameSettingsRow, _ options: GameOptions) -> (String, String, [String], String?) {
        switch row {
        case .runtime:
            let own = model.runtimeChoice.gameID(game.id) != nil
            let runtime = model.runtime(for: game)
            return ("cpu", "Runtime",
                    [own ? "This game uses \(runtime.displayName)."
                         : "The default runtime: \(runtime.displayName)."],
                    own ? "Change" : "Default")
        case .metalBackend:
            let macOS = MetalBackend.macOS
            let recipe = GameCompat.environment(for: game.id)["D3DM_MTL4"]
            let used = MetalBackend.usesMetal4(options.metalBackend, recipe: recipe) ? MetalBackend.metal4 : .metal3
            var detail: [String]
            if let choice = options.metalBackend {
                detail = ["This game: \(choice.title). Choose Metal 3 when a game fails on Metal 4."]
            } else {
                detail = ["Automatic: this game uses \(used.title)."]
            }
            if macOS < 27 { detail.append("Metal 4 needs macOS 27. This Mac has macOS \(macOS), so games use Metal 3.") }
            return ("cube.transparent", "Metal backend", detail, options.metalBackend?.title ?? "Automatic")
        case .dlss:
            let recipe = GameCompat.environment(for: game.id)["D3DM_ENABLE_METALFX"]
            let detail = GameOptions.wantsDLSS(options.dlss, recipe: recipe)
                ? "On: the game sees an NVIDIA GPU and can offer DLSS. Some games warn about the driver."
                : "Off: the game sees the GPU that D3DMetal reports by default."
            let source = options.dlss == nil
                ? (recipe == "1" ? "The game's recipe turns it on." : "Off unless you turn it on.")
                : "Your choice for this game."
            return ("sparkles", "DLSS through MetalFX", [detail, source], nil)
        case .display:
            guard model.isUnityGame(game) else {
                return ("display", "Display",
                        ["This game chooses its own display. iOdus can choose it only for Unity games now."], nil)
            }
            guard let choice = options.display else {
                return ("display", "Display", ["The game opens on the display that it used last time."], "Default")
            }
            let detail = Displays.find(choice) == nil
                ? "\(choice.name) is not connected. The game chooses its own display."
                : "The game opens in full screen on \(choice.name)."
            return ("display", "Display", [detail, "If the game has its own display setting, that setting wins."],
                    choice.name)
        case .retina:
            let screen = Self.screen(for: options.display)
            let detail = options.retina
                ? "On: the game sees \(ScreenSize.text(screen.pixels)). Sharper, but about four times the GPU work."
                : "Off: the game sees \(ScreenSize.text(screen.points)), and macOS scales it up. Faster."
            return ("rectangle.on.rectangle", "Retina resolution", [detail], nil)
        case .performance:
            let detail: String
            let value: String
            if let mode = options.overlay {
                detail = "This game: \(mode.title). The FPS counter changes at the next game start."
                value = mode.title
            } else {
                detail = "The default from Settings: \(AppSettings.performanceOverlay.title)."
                value = "Default"
            }
            return ("speedometer", "Performance overlay", [detail], value)
        case .antiCheat:
            // Only games that use Easy Anti-Cheat have this row (gameSettingsRows).
            let detail = options.withoutAntiCheat == true
                ? "On: the game starts in its offline mode."
                : "Off: the game does not start, because Easy Anti-Cheat does not run on a Mac."
            return ("shield.slash", "Play without Easy Anti-Cheat", [detail, GameConfig.antiCheatWarning], nil)
        case .resetDisplay:
            guard model.isUnityGame(game) else {
                return ("arrow.counterclockwise", "Reset display settings",
                        ["Only for Unity games: this game keeps its display settings itself."], nil)
            }
            return ("arrow.counterclockwise", "Reset display settings",
                    ["Removes the screen size, window mode, and monitor that the game saved.",
                     "Use it when the game opens with a wrong size or flashes."],
                    model.resettingDisplay == game.id ? "Resetting…" : "Reset")
        case .checkUpdates:
            if let update = model.availableUpdate(for: game) {
                return ("arrow.down.circle.fill", "Update game",
                        ["Version \(update.version) is available. Installed: \(update.installed)."], "Update")
            }
            return ("arrow.clockwise", "Check for updates",
                    [model.installedVersions[game.id].map { "Installed version: \($0)." } ?? "Checks the Store for a newer version."],
                    model.checkingGameUpdate == game.id ? "Checking…" : "Check")
        case .showInFinder:
            let path = model.downloads.installs[game.id]?.path ?? ""
            return ("folder", "Show in Finder",
                    [path.isEmpty ? "Opens the folder of the game."
                                  : path.replacingOccurrences(of: NSHomeDirectory(), with: "~")], nil)
        case .saves:
            return ("clock.arrow.circlepath", "Save backups",
                    ["Restore or delete the copies of your saves that iOdus made."], nil)
        case .move:
            if let move = model.downloads.move, move.productId == game.id {
                return ("arrow.right.circle", "Move to another folder",
                        ["Moving to \(AppModel.shortPath(move.target)): \(Bytes.text(move.completed)) of \(Bytes.text(move.total))"],
                        "\(move.percent)%")
            }
            return ("arrow.right.circle", "Move to another folder",
                    ["Moves the game files to another game folder, also on another drive."], nil)
        case .uninstall:
            return ("trash", "Uninstall",
                    ["Deletes the game files. The saves stay in the cloud and on this Mac."], nil)
        }
    }

    /// The chosen display if it is connected, else the main screen, or the
    /// 1512 × 982 screen at 2x in a snapshot without a screen.
    static func screen(for choice: DisplayChoice?) -> ScreenSize {
        if let display = Displays.find(choice) { return ScreenSize(points: display.points, scale: display.scale) }
        guard let main = NSScreen.main else { return ScreenSize(points: CGSize(width: 1512, height: 982), scale: 2) }
        return ScreenSize(points: main.frame.size, scale: main.backingScaleFactor)
    }
}
