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
        prompt.destination = Self.shortPath(downloads.destination(for: prompt.game.title, productId: prompt.game.id, in: folder).path)
        prompt.freeBytes = Bytes.freeSpace(at: folder)
    }

    /// Up and down in the install prompt: the next game folder. Other prompts have no folder.
    func changeInstallFolder(by step: Int) {
        let folders = downloads.availableFolders
        guard var prompt = installPrompt, let folder = prompt.folder, folders.count > 1,
              let index = folders.firstIndex(of: folder) else { return }
        setFolder(folders[(index + step + folders.count) % folders.count], of: &prompt)
        installPrompt = prompt
    }
}
