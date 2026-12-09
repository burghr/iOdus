import Foundation

extension AppModel {
    nonisolated static let announcedUpdatesKey = "announcedGameUpdates"
    private static let checkInterval: TimeInterval = 6 * 60 * 60

    func availableUpdate(for game: Game) -> GameUpdate? {
        game.installState == .installed ? gameUpdates[game.id] : nil
    }

    /// Reads the versions from the game folders. A folder can be on a slow drive, so this is not on the main thread.
    @discardableResult
    func loadInstalledVersions(_ ids: [String]) async -> [String: String] {
        let installs = ids.compactMap { downloads.installs[$0] }.filter { downloads.missingDrive($0.path) == nil }
        let found = await Task.detached {
            installs.reduce(into: [String: String]()) { result, install in
                result[install.productId] = GameUpdateChecker.installedVersion(
                    config: GameConfig.version(in: URL(fileURLWithPath: install.path)), recorded: install.packageVersion)
            }
        }.value
        for id in ids { installedVersions[id] = found[id] }
        return found
    }

    /// The check at the start and then every six hours.
    func checkGameUpdatesIfDue() async {
        if let last = lastGameUpdateCheck, Date().timeIntervalSince(last) < Self.checkInterval { return }
        await checkGameUpdates(downloads.updatableGames)
    }

    /// The Check for updates row of one game.
    func checkGameUpdateNow(_ game: Game) {
        guard checkingGameUpdate == nil else { return }
        guard downloads.canUpdate(game.id) else {
            showToast("iOdus cannot update \(game.title), because iOdus did not install it. Uninstall it, then install it again.", seconds: 7)
            return
        }
        checkingGameUpdate = game.id
        Task {
            let result = await checkGameUpdates([game.id])
            checkingGameUpdate = nil
            if let update = result.updates[game.id] {
                showToast("Version \(update.version) of \(game.title) is available.", seconds: 5)
            } else if result.current.contains(game.id) {
                showToast("\(game.title) is up to date.")
            } else {
                showToast("iOdus could not check for an update. \(result.failed[game.id] ?? "")", seconds: 6)
            }
        }
    }

    /// A game without an answer keeps the state that it had.
    @discardableResult
    func checkGameUpdates(_ ids: [String]) async -> GameUpdateChecker.Result {
        guard !demo, !ids.isEmpty else { return .init() }
        let installed = await loadInstalledVersions(ids)
        var result = GameUpdateChecker.Result()
        if installed.isEmpty {
            // No request: the folders have no readable version.
        } else if let cli = backendCLI {
            do {
                let latest = try await cli.packageVersions(installed.keys.sorted(), market: market)
                result = GameUpdateChecker.compare(installed: installed, latest: latest)
                if ids.count > 1 || downloads.updatableGames.count == 1 { lastGameUpdateCheck = Date() }
            } catch {
                for id in installed.keys { result.failed[id] = error.localizedDescription }
            }
        } else {
            for id in installed.keys { result.failed[id] = "It needs a signed-in account." }
        }
        for id in ids where installed[id] == nil { result.failed[id] = "The game folder has no version." }
        apply(result)
        return result
    }

    func apply(_ result: GameUpdateChecker.Result) {
        for id in result.current { gameUpdates[id] = nil }
        var announced = UserDefaults.standard.dictionary(forKey: Self.announcedUpdatesKey) as? [String: String] ?? [:]
        for (id, update) in result.updates.sorted(by: { $0.key < $1.key }) {
            gameUpdates[id] = update
            // One notification for each version, also after a new start of iOdus.
            guard announced[id] != update.version else { continue }
            announced[id] = update.version
            UserDefaults.standard.set(announced, forKey: Self.announcedUpdatesKey)
            notify(AppNotification(date: Date(), kind: .update,
                                   title: "\(game(id)?.title ?? downloads.installs[id]?.title ?? id) has an update",
                                   detail: "Version \(update.version). Select it to open the game.", action: .openGame(id)))
        }
    }

    /// Why an update of this game cannot start now, or nil.
    private func updateProblem(_ game: Game) -> String? {
        guard let install = downloads.installs[game.id] else { return "\(game.title) is not installed." }
        if playState.gameID == game.id || uploadingSaves == game.id { return "Stop \(game.title) first." }
        if let move = downloads.move, move.productId == game.id { return "iOdus moves \(game.title) now. Update it after the move." }
        if let drive = downloads.missingDrive(install.path) { return "\(game.title) is on the drive \(drive). Connect the drive first." }
        if !downloads.canUpdate(game.id) { return "iOdus cannot update \(game.title), because iOdus did not install it." }
        return nil
    }

    /// Asks before the update of an installed game.
    func requestUpdate(_ game: Game) {
        if let problem = updateProblem(game) {
            showToast(problem, seconds: 6)
            return
        }
        guard let cli = backendCLI, let install = downloads.installs[game.id] else {
            showToast("Updates need a signed-in account.")
            return
        }
        var prompt = InstallPrompt(game: game)
        prompt.isUpdate = true
        prompt.destination = Self.shortPath(install.path)
        prompt.freeBytes = Bytes.freeSpace(at: URL(fileURLWithPath: install.path))
        installPrompt = prompt
        Task {
            var stage: InstallPrompt.Stage
            do {
                if let choice = try await cli.resolvePackage(game.id, market: market).gameChoice {
                    stage = .update(choice, gameUpdates[game.id])
                } else {
                    stage = .failed("The Store has no PC package of this game now.")
                }
            } catch {
                stage = .failed(error.localizedDescription)
            }
            guard let open = installPrompt, open.game.id == game.id, open.isUpdate else { return }
            installPrompt?.stage = stage
        }
    }

    func startUpdate(_ game: Game, choice: InstallChoice, update: GameUpdate?) {
        // The state can change while the question is open.
        if let problem = updateProblem(game) {
            showToast(problem, seconds: 6)
        } else if downloads.enqueueUpdate(game: game, choice: choice, version: update?.version) {
            showToast("The update of \(game.title) is in the download queue.")
        } else {
            openDownloads(focus: game.id)
        }
    }
}
