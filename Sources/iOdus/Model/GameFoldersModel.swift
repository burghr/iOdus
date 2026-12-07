import AppKit

/// The Game folders page (Settings > Games), and the folder choice of the install prompt.
extension AppModel {
    nonisolated static func shortPath(_ path: String) -> String {
        path.hasPrefix(NSHomeDirectory() + "/") ? "~" + path.dropFirst(NSHomeDirectory().count) : path
    }

    func openGameFolders() {
        gameFolderIndex = 0
        stack.append(.gameFolders)
    }

    /// The folder of the focused row. Nil on the last row, "Add a folder".
    var focusedGameFolder: URL? {
        downloads.folders.indices.contains(gameFolderIndex) ? downloads.folders[gameFolderIndex] : nil
    }

    /// "2 games · 305 GB free", or that the drive is not connected.
    func gameFolderSpace(_ folder: URL) -> String {
        let count = downloads.gameCount(in: folder)
        let games = count == 1 ? "1 game" : "\(count) games"
        if let drive = downloads.missingDrive(folder.path) { return "\(games) · The drive \(drive) is not connected" }
        return ([games] + (Bytes.freeSpace(at: folder).map { ["\(Bytes.text($0)) free"] } ?? [])).joined(separator: " · ")
    }

    func moveGameFolders(_ d: Direction) {
        switch d {
        case .up: gameFolderIndex = max(0, gameFolderIndex - 1)
        case .down: gameFolderIndex = min(downloads.folders.count, gameFolderIndex + 1)
        default: break
        }
    }

    func tapGameFolder(_ index: Int) {
        gameFolderIndex = index
        confirmGameFolder()
    }

    /// A: the folder becomes the default for new games, or a new folder comes into the list.
    func confirmGameFolder() {
        guard let folder = focusedGameFolder else {
            chooseGameFolder()
            return
        }
        guard folder != downloads.installRoot else { return }
        downloads.setInstallRoot(folder)
        objectWillChange.send()
        showToast("New games install to \(Self.shortPath(folder.path)).")
    }

    private func chooseGameFolder() {
        guard !demo else {
            showToast("Demo mode cannot add a folder.")
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Add folder"
        panel.message = "Choose a folder for games. It can be on another drive."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addGameFolder(url)
    }

    /// Adds the folder, and the games that are in it.
    func addGameFolder(_ url: URL) {
        if let problem = downloads.addFolder(url) {
            showToast(problem, seconds: 6)
            return
        }
        gameFolderIndex = downloads.folders.count - 1
        rescanInstallFolder()
        objectWillChange.send()
    }

    /// X: takes the folder off the list. Its games stay installed.
    func removeFocusedGameFolder() {
        guard let folder = focusedGameFolder else { return }
        guard folder != downloads.installRoot else {
            showToast("New games install to this folder. Choose another folder for new games first.", seconds: 6)
            return
        }
        downloads.removeFolder(folder)
        objectWillChange.send()
        showToast("The folder is off the list. Its files and games stay.", seconds: 5)
    }

    func showGameFolder(_ folder: URL) {
        if let drive = downloads.missingDrive(folder.path) {
            showToast("The drive \(drive) is not connected.")
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    // MARK: Install prompt

    func setFolder(_ folder: URL, of prompt: inout InstallPrompt) {
        prompt.folder = folder
        let id = prompt.game.id
        let new: URL?
        if case .move = prompt.stage { new = downloads.moveDestination(id, to: folder) }
        else { new = downloads.destination(for: prompt.game.title, productId: id, in: folder) }
        prompt.destination = Self.shortPath((new ?? folder).path)
        prompt.freeBytes = Bytes.freeSpace(at: folder)
    }

    /// The folders that the install prompt or the move prompt can choose.
    func folderChoices(_ prompt: InstallPrompt) -> [URL] {
        if case .move = prompt.stage { return downloads.moveFolders(prompt.game.id) }
        return downloads.availableFolders
    }

    /// Up and down in the install and move prompts: the next game folder. Other prompts have no folder.
    func changeInstallFolder(by step: Int) {
        guard var prompt = installPrompt, let folder = prompt.folder else { return }
        let folders = folderChoices(prompt)
        guard folders.count > 1,
              let index = folders.firstIndex(of: folder) else { return }
        setFolder(folders[(index + step + folders.count) % folders.count], of: &prompt)
        installPrompt = prompt
    }

    // MARK: Move a game

    /// True when the move to the folder of the prompt is only a new name, not a copy.
    func movesOnSameDrive(_ prompt: InstallPrompt) -> Bool {
        guard let folder = prompt.folder, let path = downloads.installs[prompt.game.id]?.path else { return false }
        return GameCopy.sameDrive(URL(fileURLWithPath: path), folder)
    }

    /// A on "Move to another folder": choose the folder first. While the move runs, A can stop it.
    func requestMove(_ game: Game) {
        var prompt = InstallPrompt(game: game)
        if downloads.move?.productId == game.id {
            prompt.stage = .stopMove
            prompt.focus = 1
            installPrompt = prompt
            return
        }
        guard let path = downloads.installs[game.id]?.path else { return }
        if let drive = downloads.missingDrive(path) {
            showToast("The drive \(drive) is not connected.")
            return
        }
        guard playState.gameID != game.id, uploadingSaves != game.id else {
            showToast("Stop \(game.title) first.")
            return
        }
        guard let folder = downloads.moveFolders(game.id).first else {
            showToast("There is no other folder. Add one in Settings > Games > Game folders.", seconds: 6)
            return
        }
        prompt.stage = .move(bytes: nil)
        setFolder(folder, of: &prompt)
        installPrompt = prompt
        Task.detached {
            let bytes = try? GameCopy.size(URL(fileURLWithPath: path))
            await MainActor.run {
                guard let bytes, self.installPrompt?.game.id == game.id, self.installPrompt?.stage == .move(bytes: nil) else { return }
                self.installPrompt?.stage = .move(bytes: bytes)
            }
        }
    }

    func moveGame(_ game: Game, to folder: URL) {
        guard !demo else {
            showToast("Demo mode cannot move games.")
            return
        }
        // A game can start between the question and the answer.
        guard playState.gameID != game.id, uploadingSaves != game.id else {
            showToast("Stop \(game.title) first.")
            return
        }
        Task {
            do {
                try await downloads.moveGame(game.id, to: folder)
                showToast("\(game.title) is now in \(Self.shortPath(folder.path)).", seconds: 6)
            } catch is GameCopy.Stopped {
                showToast("The move stopped. \(game.title) stays where it was.", seconds: 6)
            } catch {
                showToast(error.localizedDescription, seconds: 10)
            }
        }
    }
}
