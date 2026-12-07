import Foundation

/// What iOdus does one time after the library loads, from its start arguments:
///   --play <product ID>      starts an installed game, as A on its page does
///   --install <product ID>   adds a game of the library to the download queue, without the question
/// A start from Terminal or from a test uses these. iOdus must not run yet:
/// `open -a iOdus --args --play 9MSVVM5NS9L6`
enum StartAction: Equatable {
    case play(String)
    case install(String)

    static func parse(_ arguments: [String]) -> StartAction? {
        for (flag, make) in [("--play", StartAction.play), ("--install", StartAction.install)] {
            guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count,
                  !arguments[i + 1].hasPrefix("-") else { continue }
            return make(arguments[i + 1].uppercased())
        }
        return nil
    }
}

/// Switches for a test, from environment variables. They do not change the saved settings.
enum TestSwitches {
    /// IODUS_METAL=3 or 4: the Metal backend of D3DMetal 4, in place of the choice in Game settings.
    static func metalBackend(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> MetalBackend? {
        switch environment["IODUS_METAL"] {
        case "3": .metal3
        case "4": .metal4
        default: nil
        }
    }

    /// IODUS_FRAME_LOG=1: Apple's Metal HUD shows, and writes the time of each frame to the game log.
    static func frameLog(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        environment["IODUS_FRAME_LOG"] == "1" ? ["MTL_HUD_ENABLED": "1", "MTL_HUD_LOG_ENABLED": "1"] : [:]
    }
}

extension AppModel {
    /// Does the start action when the online library is ready. A second load does not repeat it.
    func runStartAction() {
        guard let action = startAction else { return }
        startAction = nil
        let id = switch action { case .play(let id), .install(let id): id }
        guard let game = game(id) else {
            showToast("The game \(id) is not in your library.", seconds: 8)
            return
        }
        stack = [.home, .detail(game.id)]
        switch action {
        case .play:
            guard game.installState == .installed else {
                showToast("\(game.title) is not installed.", seconds: 8)
                return
            }
            guard playState == .idle else { return }
            playOrStop(game)
        case .install:
            guard game.installState == .notInstalled else { return }
            Task { await installNow(game) }
        }
    }

    private func installNow(_ game: Game) async {
        guard let cli = backendCLI else { return }
        do {
            guard let choice = try await cli.resolvePackage(game.id, market: market).gameChoice else {
                showToast("This game has no PC package that Xodus can install.", seconds: 8)
                return
            }
            guard let folder = downloads.availableFolders.first else {
                showToast("The drive of the game folder is not connected.", seconds: 8)
                return
            }
            if let free = Bytes.freeSpace(at: folder),
               let needed = choice.installBytes ?? choice.downloadBytes, needed > free {
                showToast("There is not enough free space for \(game.title).", seconds: 8)
                return
            }
            downloads.enqueue(game: game, choice: choice, folder: folder)
            showToast("\(game.title) is in the download queue.")
        } catch {
            showToast(error.localizedDescription, seconds: 8)
        }
    }
}
