import Foundation

enum DownloadStatus: String, Codable {
    case queued, running, paused, stopped, complete, failed
}

struct DownloadTask: Identifiable, Codable, Equatable {
    let id: String            // Store product ID
    let title: String
    let contentId: String
    var destination: String
    var tileArt: URL?
    var status: DownloadStatus = .queued
    var phase = "Waiting in the queue"
    var error: String?
    var completed: Int64 = 0
    var total: Int64?
    var rate: Int64 = 0
    var canPause = false
    /// The game of an add-on (DLC) download. Nil for a game.
    var parentId: String? = nil
    /// True for the update of an installed game. Nil in the state files of older versions.
    var isUpdate: Bool? = nil
    /// The package version of an update.
    var packageVersion: String? = nil

    var isGameUpdate: Bool { isUpdate == true }

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(completed) / Double(total))
    }

    var isActive: Bool { status != .complete }
}

struct InstalledGame: Codable, Equatable {
    let productId: String
    let title: String
    let contentId: String
    var path: String
    let installedAt: Date
    /// The game of an installed add-on (DLC). Nil for a game.
    var parentId: String? = nil
    /// The package version of the last update. Nil before the first update.
    var packageVersion: String? = nil
}

/// Makes the numbers of a download calm: they change every 2 seconds, and the speed is
/// the average of those seconds. The backend reports the speed of only 0.2 seconds.
struct DownloadMeter {
    static let interval: TimeInterval = 2
    private var start: (time: Date, completed: Int64)?

    /// The new numbers to show, or nil to keep the numbers on the screen.
    mutating func update(completed: Int64, downloading: Bool, now: Date = Date()) -> (completed: Int64, rate: Int64)? {
        guard downloading else {
            start = nil
            return (completed, 0)
        }
        guard let start else {
            self.start = (now, completed)
            return (completed, 0)
        }
        let elapsed = now.timeIntervalSince(start.time)
        guard elapsed >= Self.interval else { return nil }
        self.start = (now, completed)
        return (completed, Int64(Double(max(0, completed - start.completed)) / elapsed))
    }
}

/// The progress of a move to another drive.
struct GameMove: Equatable {
    let productId: String
    let title: String
    let target: String
    var completed: Int64 = 0
    var total: Int64 = 0

    var percent: Int { total > 0 ? Int(100 * completed / total) : 0 }
}

/// The install queue. One download runs at a time, like in Nexus.
/// State is saved in ~/Library/Application Support/iOdus/state.json.
@MainActor
final class DownloadManager {
    private(set) var tasks: [DownloadTask] = []
    private(set) var installs: [String: InstalledGame] = [:]
    var onChange: (() -> Void)?
    /// Called when a download is complete or failed (not when it stops).
    var onFinished: ((DownloadTask) -> Void)?

    var cli: XodusCLI?
    var market = "US"
    /// Files at the same time. The backend limits the connections of all files together.
    let parallel = 8

    private var process: StreamingProcess?
    private var runningID: String?
    private var lastSequence: Int64 = -1
    private var meter = DownloadMeter()
    /// The last value from the backend. The screen can be up to 2 seconds behind it.
    private var latestCompleted: Int64?
    private var terminalPhase: String?
    private var stopping = Set<String>()

    /// The move of a game to another drive that runs now.
    private(set) var move: GameMove?
    private var moveControl: GameCopy.Control?
    /// A test sets it to false, to copy also on the same drive.
    var renamesOnSameDrive = true

    nonisolated static let installRootKey = "installRoot"

    /// The folder from Settings, or ~/Games/iOdus.
    nonisolated static var installRoot: URL {
        if let path = UserDefaults.standard.string(forKey: installRootKey), !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Games/iOdus", isDirectory: true)
    }

    nonisolated static var defaultStateFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iOdus/state.json")
    }

    private let stateFile: URL
    /// The default folder for new installs. It is always one of `folders`.
    private(set) var installRoot: URL
    /// The game folders, in the order of the Game folders page.
    private(set) var folders: [URL]
    var defaults = UserDefaults.standard
    /// Where macOS mounts other drives. Only a test changes it.
    private let volumes: String

    nonisolated static let foldersKey = "gameFolders"

    /// Without `installRoot`, the folders come from the settings.
    init(stateFile: URL = DownloadManager.defaultStateFile, installRoot: URL? = nil, volumes: String = "/Volumes") {
        self.stateFile = stateFile
        self.volumes = volumes
        let root = installRoot ?? Self.installRoot
        self.installRoot = root
        folders = [root]
        load()
        guard installRoot == nil else { return }
        // Before iOdus had more than one folder, a change of the folder left the installed
        // games in the old one. So the first list also has the folders of these games.
        let saved = defaults.stringArray(forKey: Self.foldersKey)
            ?? installs.values.filter { $0.parentId == nil }.map { ($0.path as NSString).deletingLastPathComponent }.sorted()
        for path in saved where !folders.contains(where: { Self.clean($0.path) == Self.clean(path) }) {
            folders.append(URL(fileURLWithPath: path, isDirectory: true))
        }
    }

    // MARK: - Game folders

    nonisolated static func clean(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Makes a game folder the default for new installs. Installed games stay where they are.
    func setInstallRoot(_ url: URL) {
        installRoot = url
        defaults.set(url.path, forKey: Self.installRootKey)
        saveFolders()
    }

    /// Adds a game folder. Returns the reason when iOdus cannot use it.
    func addFolder(_ url: URL) -> String? {
        if folders.contains(where: { Self.clean($0.path) == Self.clean(url.path) }) { return "This folder is in the list." }
        if GameConfig.configFile(in: url) != nil {
            return "This is the folder of one game. Choose the folder that contains it."
        }
        guard FileManager.default.isWritableFile(atPath: url.path) else { return "iOdus cannot write to this folder." }
        folders.append(url)
        saveFolders()
        return nil
    }

    /// Takes a folder off the list. The files stay, and so do the records of its games.
    func removeFolder(_ url: URL) {
        guard url != installRoot else { return }
        folders.removeAll { $0 == url }
        saveFolders()
    }

    private func saveFolders() {
        defaults.set(folders.map(\.path), forKey: Self.foldersKey)
    }

    /// The name of the drive of a path when the drive is not connected, else nil.
    func missingDrive(_ path: String) -> String? {
        let root = volumes + "/"
        guard path.hasPrefix(root), let name = path.dropFirst(root.count).split(separator: "/").first,
              !FileManager.default.fileExists(atPath: root + name) else { return nil }
        return String(name)
    }

    /// The folders for a new install: the default first, without the drives that are not connected.
    var availableFolders: [URL] {
        ([installRoot] + folders.filter { $0 != installRoot }).filter { missingDrive($0.path) == nil }
    }

    /// The number of installed games in a game folder.
    func gameCount(in folder: URL) -> Int {
        let root = Self.clean(folder.path)
        return installs.values.filter { $0.parentId == nil && Self.clean(($0.path as NSString).deletingLastPathComponent) == root }.count
    }

    // MARK: - Queries

    func installState(for productId: String) -> InstallState {
        let task = tasks.first { $0.id == productId && $0.isActive }
        if let install = installs[productId] {
            guard let task, task.isGameUpdate else { return .installed }
            // A stopped update that did not change the game files yet does not block the game.
            if [.stopped, .failed].contains(task.status), !UpdateFiles.isIncomplete(install.path) { return .installed }
        }
        return task.map { .downloading(progress: $0.fraction ?? 0) } ?? .notInstalled
    }

    /// True for a game that iOdus can update: the folder has the package data of the backend.
    /// Without it, an update writes over the files of the game, and a stopped update breaks the game.
    func canUpdate(_ productId: String) -> Bool {
        guard let install = installs[productId], install.parentId == nil, missingDrive(install.path) == nil else { return false }
        return UpdateFiles.hasPackageData(install.path)
    }

    /// The installed games for the update check, without the ones in the download list.
    var updatableGames: [String] {
        installs.keys.filter { id in canUpdate(id) && !tasks.contains { $0.id == id && $0.isActive } }.sorted()
    }

    func task(_ productId: String) -> DownloadTask? { tasks.first { $0.id == productId } }

    /// A folder name from the title, unique in the game folder (nil: the default folder).
    func destination(for title: String, productId: String, in folder: URL? = nil) -> URL {
        let root = folder ?? installRoot
        let allowed = CharacterSet.alphanumerics.union(.init(charactersIn: " -_.&'()"))
        var name = String(title.unicodeScalars.filter { allowed.contains($0) }).trimmingCharacters(in: .whitespaces)
        if name.isEmpty || name.hasPrefix(".") { name = productId }
        let used = Set(tasks.map(\.destination) + installs.values.map(\.path))
        var url = root.appendingPathComponent(name, isDirectory: true)
        if used.contains(url.path) || (FileManager.default.fileExists(atPath: url.path) && installs[productId] == nil) {
            url = root.appendingPathComponent("\(name) (\(productId))", isDirectory: true)
        }
        return url
    }

    // MARK: - Actions

    func enqueue(game: Game, choice: InstallChoice, folder: URL? = nil) {
        if let index = tasks.firstIndex(where: { $0.id == game.id }) {
            if tasks[index].status == .complete { tasks.remove(at: index) } else { resume(game.id); return }
        }
        let task = DownloadTask(id: game.id, title: game.title, contentId: choice.contentId,
                                destination: destination(for: game.title, productId: game.id, in: folder).path,
                                tileArt: game.tileArt, total: choice.downloadBytes)
        tasks.append(task)
        changed()
        startNext()
    }

    /// Adds the update of an installed game to the queue. It goes to the folder of the game.
    /// Returns false when the update is already in the queue, or the game cannot update now.
    @discardableResult
    func enqueueUpdate(game: Game, choice: InstallChoice, version: String?) -> Bool {
        guard canUpdate(game.id), move?.productId != game.id, let install = installs[game.id],
              !tasks.contains(where: { $0.id == game.id && [.queued, .running, .paused].contains($0.status) }) else { return false }
        // The backend keeps the progress of a stopped update in the game folder.
        tasks.removeAll { $0.id == game.id }
        tasks.append(DownloadTask(id: game.id, title: game.title, contentId: choice.contentId, destination: install.path,
                                  tileArt: game.tileArt, total: choice.downloadBytes, isUpdate: true, packageVersion: version))
        changed()
        startNext()
        return true
    }

    /// True when the add-on is installed or in the list (not failed or stopped).
    func hasAddOn(_ id: String) -> Bool {
        installs[id] != nil || tasks.contains { $0.id == id && [.queued, .running, .paused, .complete].contains($0.status) }
    }

    /// Adds the package of an add-on (DLC) to the queue. It goes to the DLC
    /// folder of its installed game. Returns false when the game is not installed
    /// or the add-on is already installed or in the list.
    @discardableResult
    func enqueueAddOn(_ addOn: AddOn, gameId: String, choice: InstallChoice) -> Bool {
        guard let game = installs[gameId], game.parentId == nil, choice.productId == addOn.id,
              !hasAddOn(addOn.id), move?.productId != gameId else { return false }
        tasks.removeAll { $0.id == addOn.id && $0.status != .running }
        let task = DownloadTask(id: addOn.id, title: addOn.title, contentId: choice.contentId,
                                destination: AddOnRules.destination(gamePath: game.path, addOnId: addOn.id).path,
                                tileArt: addOn.tileArt, total: choice.downloadBytes, parentId: gameId)
        tasks.append(task)
        changed()
        startNext()
        return true
    }

    /// A on a download: pause, resume, or start again.
    func toggle(_ id: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[index].status {
        case .running:
            guard tasks[index].canPause, runningID == id else { return }
            process?.send(#"{"schema":1,"command":"pause"}"#)
            tasks[index].phase = "Pausing…"
            changed()
        case .paused:
            if runningID == id {
                process?.send(#"{"schema":1,"command":"resume"}"#)
                tasks[index].phase = "Resuming…"
                changed()
            } else {
                resume(id)
            }
        case .stopped, .failed:
            resume(id)
        case .queued, .complete:
            break
        }
    }

    /// X on a download: stop it (files stay), or remove a stopped one from the list.
    func stopOrRemove(_ id: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        switch tasks[index].status {
        case .running, .paused, .queued:
            if runningID == id {
                // The CLI stops on SIGINT and keeps the files for a later resume.
                stopping.insert(id)
                tasks[index].phase = "Stopping…"
                process?.interrupt()
            } else {
                tasks[index].status = .stopped
                tasks[index].phase = "Stopped. The files are kept."
            }
            changed()
        case .stopped, .failed, .complete:
            tasks.remove(at: index)
            changed()
        }
    }

    /// Applies the limit from Settings to the running download at once.
    func applyDownloadLimit() {
        process?.send(#"{"schema":1,"command":"set-download-limit","kibPerSecond":\#(AppSettings.downloadLimitKiB)}"#)
    }

    /// At app quit: stop the running download so that it can resume later. A move stops, and the game stays.
    func stopForQuit() {
        moveControl?.stop()
        if let id = runningID {
            stopping.insert(id)
            process?.interrupt()
        }
        save()
    }

    // MARK: - Running

    private func resume(_ id: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        if let move, (tasks[index].parentId ?? id) == move.productId {
            tasks[index].status = .failed
            tasks[index].error = "iOdus moves \(move.title) now. Try again after the move."
            changed()
            return
        }
        tasks[index].status = .queued
        tasks[index].error = nil
        tasks[index].phase = "Waiting in the queue"
        changed()
        startNext()
    }

    private func startNext() {
        guard runningID == nil, let cli,
              let index = tasks.firstIndex(where: { $0.status == .queued }) else { return }
        let task = tasks[index]
        if let drive = missingDrive(task.destination) {
            tasks[index].status = .failed
            tasks[index].error = "The drive \(drive) is not connected."
            tasks[index].phase = "The download could not start"
            changed()
            startNext()
            return
        }
        // A download from an earlier iOdus (for example after a force quit) can
        // still run and hold the lock of the folder. Stop it first; its files stay.
        let orphans = Orphans.find(cli: cli.url, arguments: ["streaming", task.id])
        if !orphans.isEmpty {
            runningID = task.id
            tasks[index].status = .running
            tasks[index].phase = "Stopping an earlier download of this game…"
            changed()
            Task { [weak self] in
                _ = await Orphans.stop(orphans)
                guard let self else { return }
                self.runningID = nil
                if let i = self.tasks.firstIndex(where: { $0.id == task.id }), self.tasks[i].status == .running {
                    if self.stopping.remove(task.id) != nil {
                        self.tasks[i].status = .stopped
                        self.tasks[i].phase = "Stopped. The files are kept."
                    } else {
                        self.tasks[i].status = .queued
                    }
                }
                self.changed()
                self.startNext()
            }
            return
        }
        // An add-on goes into the folder of its game, which exists.
        if task.parentId == nil {
            try? FileManager.default.createDirectory(atPath: (task.destination as NSString).deletingLastPathComponent,
                                                     withIntermediateDirectories: true)
        }
        let args = ["streaming", task.id, task.destination,
                    "--parallel", String(parallel), "--market", market,
                    "--selected-content-id", task.contentId,
                    "--download-limit-kib", String(AppSettings.downloadLimitKiB),
                    "--progress-json", "--control-stdin"]
        let process = StreamingProcess(url: cli.url, arguments: args)
        lastSequence = -1
        meter = DownloadMeter()
        latestCompleted = nil
        terminalPhase = nil
        tasks[index].status = .running
        tasks[index].phase = "Starting…"
        runningID = task.id
        self.process = process
        changed()
        do {
            try process.start(
                onLine: { [weak self] line in self?.handle(line: line, id: task.id) },
                onExit: { [weak self] code, stderr in self?.finish(id: task.id, code: code, stderr: stderr) })
        } catch {
            runningID = nil
            self.process = nil
            tasks[index].status = .failed
            tasks[index].error = error.localizedDescription
            tasks[index].phase = "The download could not start"
            changed()
            startNext()
        }
    }

    private static let phaseText = [
        "initializing": "Preparing download",
        "metadata": "Reading package data",
        "downloading": "Downloading",
        "finalizing": "Finishing the installation",
        "complete": "Installed",
        "failed": "The installation failed",
    ]

    /// Until the backend knows the size, it reports 0 bytes, also for a download that
    /// resumes. The last known value then stays, so that the bar does not go back to 0.
    nonisolated static func completed(after record: ProgressRecord, known: Int64) -> Int64 {
        record.totalBytes == nil ? known : record.completedBytes
    }

    private func handle(line: String, id: String) {
        guard let record = ProgressRecord.parse(line), record.sequence > lastSequence, terminalPhase == nil,
              let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        lastSequence = record.sequence
        if record.phase == "complete" || record.phase == "failed" { terminalPhase = record.phase }
        var task = tasks[index]
        let completed = Self.completed(after: record, known: task.completed)
        latestCompleted = completed
        if let shown = meter.update(completed: completed,
                                    downloading: record.phase == "downloading" && !record.paused) {
            task.completed = shown.completed
            task.rate = shown.rate
        }
        task.total = record.totalBytes ?? task.total
        task.canPause = record.canPause && record.phase == "downloading"
        if !stopping.contains(id) {
            task.status = record.paused ? .paused : .running
            task.phase = record.paused ? "Paused" : Self.phaseText[record.phase] ?? record.phase
        }
        tasks[index] = task
        changed(save: false)
    }

    private func finish(id: String, code: Int32, stderr: String) {
        process = nil
        runningID = nil
        let stopped = stopping.remove(id) != nil
        if let index = tasks.firstIndex(where: { $0.id == id }) {
            var task = tasks[index]
            task.completed = latestCompleted ?? task.completed
            task.rate = 0
            task.canPause = false
            if stopped || code == 130 {
                task.status = .stopped
                task.phase = "Stopped. The files are kept."
            } else if code == 0 && terminalPhase == "complete" {
                task.status = .complete
                task.phase = task.isGameUpdate ? "Updated" : "Installed"
                task.completed = task.total ?? task.completed
                installs[id] = InstalledGame(productId: id, title: task.title, contentId: task.contentId,
                                             path: task.destination, installedAt: Date(), parentId: task.parentId,
                                             packageVersion: task.packageVersion)
            } else {
                task.status = .failed
                task.error = XodusCLI.message(from: stderr)
                task.phase = code == 0 ? "The backend did not confirm the installation" : "The download failed"
            }
            tasks[index] = task
            if task.status == .complete || task.status == .failed { onFinished?(task) }
        }
        changed()
        startNext()
    }

    // MARK: - State

    private func changed(save: Bool = true) {
        if save { self.save() }
        onChange?()
    }

    private struct SavedState: Codable {
        var installs: [String: InstalledGame]
        var tasks: [DownloadTask]
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateFile),
              let state = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        // A game folder that the user deleted is not installed. A game on a drive that is
        // not connected stays in the list.
        installs = state.installs.filter {
            FileManager.default.fileExists(atPath: $0.value.path) || missingDrive($0.value.path) != nil
        }
        tasks = state.tasks.map { task in
            var task = task
            if [.queued, .running, .paused].contains(task.status) {
                task.status = .stopped
                task.phase = "Stopped. Press A to resume."
            }
            task.rate = 0
            task.canPause = false
            return task
        }
    }

    // MARK: Uninstall

    /// Why a game folder must not be deleted, or nil when it is safe.
    /// The folder must be the recorded install folder, a real game folder
    /// (MicrosoftGame.config), and not the home folder, a top-level folder,
    /// or the install root itself.
    nonisolated static func uninstallProblem(path: String, home: String = NSHomeDirectory(),
                                             installRoot: String? = nil) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let clean = url.path
        let parts = url.pathComponents.filter { $0 != "/" }
        let homeURL = URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath()
        if !path.hasPrefix("/") || parts.count < 3 || clean == homeURL.path
            || clean == installRoot.map({ URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }) {
            return "iOdus does not delete \(clean)."
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: clean, isDirectory: &isFolder), isFolder.boolValue else {
            return "The game folder does not exist."
        }
        guard GameConfig.configFile(in: url) != nil else {
            return "\(clean) has no MicrosoftGame.config, so iOdus does not delete it."
        }
        return nil
    }

    /// Deletes the game folder and forgets the install. The saves are not in it.
    func uninstall(_ productId: String) throws {
        guard let install = installs[productId] else { throw BackendError.failed("The game is not installed.") }
        if move?.productId == productId { throw BackendError.failed("iOdus moves this game now.") }
        // A stopped update goes away with the game.
        if let task = task(productId), task.status != .complete, !(task.isGameUpdate && [.stopped, .failed].contains(task.status)) {
            throw BackendError.failed("A download of this game is in the list. Remove it first.")
        }
        if let task = tasks.first(where: { $0.parentId == productId && $0.status != .complete }) {
            throw BackendError.failed("A download of \(task.title) is in the list. Remove it first.")
        }
        if let drive = missingDrive(install.path) {
            throw BackendError.failed("The drive \(drive) is not connected.")
        }
        if FileManager.default.fileExists(atPath: install.path) {
            for folder in folders {
                if let problem = Self.uninstallProblem(path: install.path, installRoot: folder.path) {
                    throw BackendError.failed(problem)
                }
            }
            try FileManager.default.removeItem(atPath: install.path)
        }
        installs[productId] = nil
        tasks.removeAll { $0.id == productId }
        // The add-ons were in the game folder.
        for (id, addOn) in installs where addOn.parentId == productId { installs[id] = nil }
        tasks.removeAll { $0.parentId == productId }
        save()
        onChange?()
    }

    // MARK: Move

    /// The folder of an installed game after a move to a game folder. It keeps its name.
    func moveDestination(_ productId: String, to folder: URL) -> URL? {
        guard let install = installs[productId] else { return nil }
        let name = (install.path as NSString).lastPathComponent
        return [name, "\(name) (\(productId))"].map { folder.appendingPathComponent($0, isDirectory: true) }.first { url in
            !FileManager.default.fileExists(atPath: url.path) && !tasks.contains { $0.destination == url.path }
        }
    }

    /// The game folders that a game can move to.
    func moveFolders(_ productId: String) -> [URL] {
        guard let install = installs[productId] else { return [] }
        let now = Self.clean((install.path as NSString).deletingLastPathComponent)
        return availableFolders.filter { Self.clean($0.path) != now }
    }

    /// Moves an installed game, with its add-ons, to another game folder. On the same drive
    /// the folder gets a new path at once. To another drive iOdus copies the files, then
    /// changes the record, then deletes the old files. Until the copy is complete, the game
    /// stays where it is. Throws `GameCopy.Stopped` after a stop.
    func moveGame(_ productId: String, to folder: URL) async throws {
        guard let install = installs[productId], install.parentId == nil else {
            throw BackendError.failed("The game is not installed.")
        }
        if let move { throw BackendError.failed("iOdus moves \(move.title) now. Wait until this move is done.") }
        if let task = tasks.first(where: { ($0.parentId ?? $0.id) == productId && [.queued, .running, .paused].contains($0.status) }) {
            throw BackendError.failed("A download of \(task.title) runs. Wait, or stop it first.")
        }
        for path in [install.path, folder.path] {
            if let drive = missingDrive(path) { throw BackendError.failed("The drive \(drive) is not connected.") }
        }
        // The move deletes the old folder, so the rules of an uninstall apply.
        for root in folders {
            if let problem = Self.uninstallProblem(path: install.path, installRoot: root.path) { throw BackendError.failed(problem) }
        }
        guard !(Self.clean(folder.path) + "/").hasPrefix(Self.clean(install.path) + "/") else {
            throw BackendError.failed("The new folder is in the folder of the game.")
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let target = moveDestination(productId, to: folder) else {
            throw BackendError.failed("\(AppModel.shortPath(folder.path)) already has a folder of this game.")
        }
        let source = URL(fileURLWithPath: install.path, isDirectory: true)
        if renamesOnSameDrive, GameCopy.sameDrive(source, folder), rename(source.path, target.path) == 0 {
            changePath(of: productId, from: source.path, to: target.path)
            return
        }

        let control = GameCopy.Control()
        moveControl = control
        move = GameMove(productId: productId, title: install.title, target: target.path)
        onChange?()
        // The Mac must not sleep in the middle of a long copy.
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                             reason: "Move a game to another drive")
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            move = nil
            moveControl = nil
            onChange?()
        }
        let staging = folder.appendingPathComponent(GameCopy.prefix + UUID().uuidString, isDirectory: true)
        try await Task.detached(priority: .userInitiated) {
            do {
                var last = Date.distantPast
                try GameCopy.copy(source, to: staging, control: control) { done, total in
                    guard done == total || Date().timeIntervalSince(last) > 0.5 else { return }
                    last = Date()
                    Task { @MainActor in self.moveProgress(productId, done, total) }
                }
                if control.isStopped { throw GameCopy.Stopped() }
                guard rename(staging.path, target.path) == 0 else {
                    throw BackendError.failed("iOdus could not name the new folder: \(String(cString: strerror(errno))).")
                }
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
        }.value
        changePath(of: productId, from: source.path, to: target.path)
        // With the hidden name, the next start of iOdus can complete a delete that did not end.
        let old = source.deletingLastPathComponent().appendingPathComponent(GameCopy.prefix + UUID().uuidString)
        let problem = await Task.detached {
            do {
                try FileManager.default.moveItem(at: source, to: old)
                try FileManager.default.removeItem(at: old)
                return nil as String?
            } catch { return error.localizedDescription }
        }.value
        if let problem {
            throw BackendError.failed("\(install.title) is in the new folder, but iOdus could not delete all the old files: \(problem)")
        }
    }

    func stopMove() { moveControl?.stop() }

    private func moveProgress(_ productId: String, _ done: Int64, _ total: Int64) {
        guard move?.productId == productId else { return }
        move?.completed = done
        move?.total = total
        onChange?()
    }

    /// The new path of a game, its add-ons, and their entries in the download list.
    private func changePath(of productId: String, from old: String, to new: String) {
        func changed(_ path: String) -> String {
            path == old || path.hasPrefix(old + "/") ? new + path.dropFirst(old.count) : path
        }
        for (id, item) in installs where (item.parentId ?? id) == productId { installs[id]?.path = changed(item.path) }
        for i in tasks.indices where (tasks[i].parentId ?? tasks[i].id) == productId {
            tasks[i].destination = changed(tasks[i].destination)
        }
        save()
        onChange?()
    }

    /// Deletes what a move left when iOdus ended in the middle of it.
    func removeOldMoves() {
        guard move == nil else { return }
        let old = folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
                .filter { $0.hasPrefix(GameCopy.prefix) && UUID(uuidString: String($0.dropFirst(GameCopy.prefix.count))) != nil }
                .map { folder.appendingPathComponent($0) }
        }
        guard !old.isEmpty else { return }
        Task.detached(priority: .utility) { for url in old { try? FileManager.default.removeItem(at: url) } }
    }

    // MARK: Rescan

    /// What a rescan of the game folders changed.
    struct RescanResult: Equatable {
        var added: [InstalledGame] = []
        var copies: [String] = []       // Folders of a game that has a record with another folder
        var forgotten: [String] = []    // Titles whose folder in a game folder is gone
    }

    /// The product ID in MicrosoftGame.Config: the first <StoreId> that is not
    /// the zero placeholder.
    nonisolated static func storeId(inConfig text: String) -> String? {
        let pattern = #"<StoreId>\s*([A-Za-z0-9]{12})\s*</StoreId>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text) else { continue }
            let id = text[r].uppercased()
            if id != "000000000000" { return id }
        }
        return nil
    }

    /// Finds games in the game folders that have no record, for example after a
    /// fresh install of iOdus. It also forgets records whose folder in a game
    /// folder is gone. It never deletes files.
    /// `titles` gives the library names; a folder of an unknown game keeps its folder name.
    func rescan(titles: [String: String]) -> RescanResult {
        var result = RescanResult()
        for folder in folders { rescan(folder, titles: titles, result: &result) }
        if !result.added.isEmpty || !result.forgotten.isEmpty {
            save()
            onChange?()
        }
        return result
    }

    private func rescan(_ gameFolder: URL, titles: [String: String], result: inout RescanResult) {
        let fm = FileManager.default
        let root = gameFolder.standardizedFileURL.resolvingSymlinksInPath()
        // An unmounted drive: do not forget the games on it.
        guard fm.fileExists(atPath: root.path) else { return }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"

        for (id, install) in installs.sorted(by: { $0.key < $1.key }) {
            let path = URL(fileURLWithPath: install.path).standardizedFileURL.resolvingSymlinksInPath().path
            if path.hasPrefix(rootPath), !fm.fileExists(atPath: path) {
                installs[id] = nil
                result.forgotten.append(install.title)
            }
        }

        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                                                   options: [.skipsHiddenFiles])) ?? []
        for folder in folders.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .creationDateKey])
            guard values?.isDirectory == true,
                  let text = try? String(contentsOf: folder.appendingPathComponent("MicrosoftGame.Config"), encoding: .utf8),
                  let id = Self.storeId(inConfig: text) else { continue }
            // A download writes into its folder: leave it alone.
            if let task = task(id), task.status != .complete { continue }
            if let install = installs[id] {
                let known = URL(fileURLWithPath: install.path).standardizedFileURL.resolvingSymlinksInPath().path
                if known != folder.standardizedFileURL.resolvingSymlinksInPath().path {
                    result.copies.append(folder.lastPathComponent)
                }
                continue
            }
            let game = InstalledGame(productId: id, title: titles[id] ?? folder.lastPathComponent, contentId: "",
                                     path: folder.path, installedAt: values?.creationDate ?? Date())
            installs[id] = game
            result.added.append(game)
        }
    }

    /// The size of a folder on disk, for the uninstall prompt.
    nonisolated static func folderSize(_ path: String) -> Int64 {
        var total: Int64 = 0
        let files = FileManager.default.enumerator(at: URL(fileURLWithPath: path),
                                                   includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey])
        while let file = files?.nextObject() as? URL {
            let values = try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            total += Int64(values?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    func save() {
        let state = SavedState(installs: installs, tasks: tasks.filter { $0.status != .complete })
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? data.write(to: stateFile, options: .atomic)
    }
}

enum Bytes {
    static func text(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func rate(_ value: Int64) -> String {
        "\(ByteCountFormatter.string(fromByteCount: value, countStyle: .file))/s"
    }

    /// Free space on the volume of a folder. The folder can be missing:
    /// then the nearest parent folder that exists gives the volume.
    static func freeSpace(at url: URL) -> Int64? {
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.path), folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first value also counts files that macOS can remove, but it is 0 on drives such as exFAT.
        if let bytes = values?.volumeAvailableCapacityForImportantUsage, bytes > 0 { return bytes }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }
}
