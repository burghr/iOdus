import AppKit
import SwiftUI

enum Screen: Hashable {
    case home
    case library
    case downloads
    case settings
    case friends
    case store
    case storeItem(String)
    case achievements(String)       // Xbox title ID
    case messages
    case conversation(String)       // XUID of the friend
    case achievementHub
    case detail(Game.ID)
    case saveBackups(Game.ID)
    case runtimes(Game.ID?)         // nil: the default runtime (Settings)
    case gameSettings(Game.ID)      // The runtime, Retina mode, and overlay of one game
    case compatibility(Game.ID)     // How well one game runs, and what the player must do
    case compatibilityChanges(Game.ID) // What iOdus changes for the game, in words
    case reportGame(Game.ID)        // The player's report: how well the game runs
    case gameFolders                // The folders for game installs (Settings)
}

enum Direction {
    case up, down, left, right
}

/// The state of the Microsoft account and the library.
enum AccountState: Equatable {
    case checking
    case signedOut
    case signingIn
    case loading
    case ready
    case failed(String)
}

enum LoadState: Equatable {
    case idle, loading, ready
    case failed(String)
}

enum StoreFocus {
    case search, rows, results
}

enum LibraryFocus {
    case grid, filters, hideScoreOne, search
}

enum LibraryFilter: String, CaseIterable {
    case all = "All games"
    case owned = "Owned"
    case gamePass = "Game Pass"
    case installed = "Installed"
}

/// The dialog before a download starts.
struct InstallPrompt: Equatable {
    enum Stage: Equatable {
        case loading
        case ready(InstallChoice)
        case update(InstallChoice, GameUpdate?)         // An installed game: 0 = Update, 1 = Cancel
        case failed(String)
        case saveConflict(local: Date?, cloud: Date?)   // Not an install: choose a save before Play
        case runtimeUpdate(RuntimeDownload, installed: Int) // Before Play: 0 = Update, 1 = Play now, 2 = Cancel
        case restoreBackup(SaveBackup)                  // 0 = Restore, 1 = Cancel
        case deleteBackup(SaveBackup)                   // 0 = Delete, 1 = Cancel
        case uninstall(path: String, bytes: Int64?)     // 0 = Uninstall, 1 = Cancel
        case move(bytes: Int64?)                        // 0 = Move, 1 = Cancel
        case stopMove                                   // 0 = Stop the move, 1 = Continue
        case offlinePC(changes: String?)                // Not a game: 0 = Make offline PC, 1 = Cancel
        case signOut                                    // Not a game: 0 = Sign out, 1 = Cancel
        case askReport(runtimeID: String)               // After a game: 0 = Report, 1 = Not now, 2 = Do not ask again
    }

    /// 0 = Install, 1 = Cancel; for a save conflict 0 = cloud, 1 = Mac, 2 = Cancel.
    var buttonCount: Int {
        if case .saveConflict = stage { return 3 }
        if case .runtimeUpdate = stage { return 3 }
        if case .askReport = stage { return 3 }
        if case .failed = stage { return 1 }     // 0 = Close
        return 2
    }

    let game: Game
    var stage: Stage = .loading
    var focus = 0           // 0 = Install, 1 = Cancel
    var folder: URL?        // The game folder of a new install
    var isUpdate = false    // The update of an installed game, also while the stage is .loading
    var destination = ""
    var freeBytes: Int64?
}

/// The navigation state. The keyboard, the mouse, and the controller all call
/// `move`, `confirm`, `back`, and `xPressed`, so that the inputs act the same.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var games: [Game] = []
    @Published var stack: [Screen] = [.home] {
        didSet { if stack != oldValue, playMenuIndex != nil { playMenuIndex = nil } }
    }
    @Published var account: AccountState = .checking
    @Published var gamertag = ""
    @Published var gamerpic: NSImage?
    @Published var accountName = ""
    @Published var gamerscore: Int?
    @Published var controllers: [ControllerStatus] = []
    @Published var statusPanel: StatusPanel?
    @Published var network = NetworkStatus()
    /// The offline PC setting of the account (Settings > Account).
    @Published var offlinePC: OfflinePCState = .unknown
    /// True while the library is the stored one of the last online session.
    @Published var libraryFromCache = false
    /// The offline licenses and the stored library. Tests set temporary locations.
    var licenseFolder = OfflineLicenses.folder { didSet { launcher.licenseFolder = licenseFolder } }
    var libraryCacheFile = LibraryCache.file
    var offlineDefaults = UserDefaults.standard
    /// When each game started, to find the offline license of that start.
    var playStarted: [String: Date] = [:]
    var notificationStore = NotificationStore()
    @Published var notifications: [AppNotification] = []
    @Published var notificationIndex = 0
    /// The title history entry of a game at its start, to find new achievements at its end.
    var playBaseline: [String: PlayedTitle] = [:]
    /// Watches the achievements of the running game (popups).
    var achievementWatcher: AchievementWatcher?
    /// The product ID of a game whose saves upload after it ended.
    @Published var uploadingSaves: String?
    /// True while Microsoft's Visual C++ runtime installs in the prefix.
    @Published var installingVCRuntime = false
    @Published var resettingDisplay: Game.ID?   // The game whose display settings iOdus resets now
    /// The installed runtimes (GPTK first) and the choices of the player.
    @Published var runtimes: [GameRuntime] = RuntimeCatalog.discover()
    var runtimeChoice = RuntimeChoice(defaults: .standard)
    var gameOptions = GameOptionsStore(defaults: .standard)
    @Published var runtimeIndex = 0         // -1: the technology box at the top of the runtimes page
    @Published var runtimeFamily: RuntimeFamily = .d3dmetal  // The technology the runtimes page shows
    /// The runtime download that runs now, and the downloads that iOdus offers.
    @Published var runtimeDownload: RuntimeDownloadState?
    var runtimeDownloadCatalog: [RuntimeDownload] = RuntimeDownload.catalog
    /// The runtime updates ("<id>-<release>") that the player skipped with "Play now".
    /// iOdus asks again after its next start.
    var skippedRuntimeUpdates: Set<String> = []

    // Friends
    @Published var friends: [Friend] = []
    @Published var friendsState: LoadState = .idle
    @Published var friendIndex = 0
    @Published var friendCard: FriendCard?
    var friendsLoadedAt: Date?

    // Messages
    @Published var inbox: [InboxItem] = []
    @Published var inboxState: LoadState = .idle
    @Published var messageIndex = 0
    @Published var conversations: [String: [ChatMessage]] = [:]
    @Published var conversationState: LoadState = .idle
    @Published var chatDraft = ""
    @Published var sendingMessage = false
    @Published var playerProfiles: [String: PlayerProfile] = [:]
    var seenMessages = SeenMessages()
    var socialChannel: SocialChannel?
    var inboxTimer: Timer?
    var conversationTimer: Timer?
    var inboxChecked = false

    // Achievements, by Xbox title ID
    @Published var achievementLists: [String: AchievementList] = [:]
    @Published var achievementState: LoadState = .idle
    @Published var achievementIndex = 0
    @Published var showSecrets = false
    /// Name and art for each achievement page, by title ID.
    var achievementTitles: [String: AchievementTitle] = [:]
    // The title history: recent games with achievement counts, newest first.
    @Published var titleHistory: [PlayedTitle] = []
    @Published var historyState: LoadState = .idle
    @Published var hubIndex = 0
    var historyLoadedAt: Date?

    // Store
    @Published var storeRows: [StoreRow] = []
    @Published var storeState: LoadState = .idle
    @Published var storeFocus: StoreFocus = .rows
    @Published var storeRow = 0
    @Published var storeIndex: [Int] = []
    @Published var storeSearch = ""
    @Published var storeResults: [StoreItem] = []
    @Published var storeSearchState: LoadState = .idle
    @Published var storeResultIndex = 0
    /// The focus on a Store page: 0 is the xbox.com button, 1 and up the media strip.
    @Published var storeItemIndex = 0
    /// The row whose "See all" page is open. The page uses the search result grid.
    @Published var storeBrowse: StoreRow?
    @Published var storeBrowseAlphabetical = false
    var storeBrowseItems: [StoreItem] = []
    /// The position in `storeBrowse.all` of the next game a "See all" page loads.
    var storeBrowseNext = 0
    /// The furthest tile of the grid that has shown, to keep loading ahead of it.
    var storeBrowseSeen = 0
    var storeBrowseLoading = false
    /// Games of a "See all" page whose batch failed to load.
    @Published var storeBrowseMissing = 0
    /// Tests replace the catalog request of one "See all" batch.
    var storeBatchFetch: (([String], Bool) async throws -> [StoreItem])?
    /// The details of each Store page, by product ID.
    @Published var storeDetails: [String: StoreDetails] = [:]
    /// The media item that the full-screen viewer shows, or nil.
    @Published var storeMedia: Int?
    var storeItems: [String: StoreItem] = [:]
    var storeLoadedAt: Date?
    var storeSearchTask: Task<Void, Never>?
    @Published var backendInfo: BackendInfo?
    @Published var exportingLogs = false
    @Published var installPrompt: InstallPrompt?
    /// The setup after the sign-in (Rosetta and the game runtime), or nil.
    @Published var setup: SetupFlow?
    var setupTask: Task<Void, Never>?
    /// Tests put the runtime into a temporary folder.
    var setupRootOverride: URL?
    @Published var toast: String?
    @Published private(set) var downloadTasks: [DownloadTask] = []
    @Published private(set) var playState: PlayState = .idle

    // Home: row 0 = recent games (plus a "My games & apps" tile), row 1 = shortcuts.
    @Published var homeRow = 0
    @Published var homeIndex = [0, 0]
    @Published var libraryIndex = 0
    @Published var libraryFilter: LibraryFilter = .all
    /// The switch below the filters: hide the games whose tile has a 1.
    @Published private(set) var hideScoreOne = AppSettings.hideScoreOne
    /// Where the focus is in the library: the grid, the filter list, the switch below it, or the search box.
    @Published var libraryFocus: LibraryFocus = .grid
    @Published var librarySearch = ""
    @Published var detailIndex = 0
    /// The focused item of the open menu next to Play or Install (playMenuActions). Nil: closed.
    @Published var playMenuIndex: Int?
    /// The focused picture of the game page's media strip, or nil on the buttons.
    @Published var detailMediaIndex: Int?
    @Published var saveBackupList: [SaveBackup] = []
    @Published var backupIndex = 0
    @Published var gameFolderIndex = 0
    /// The save locations. Tests set them to temporary folders.
    var saveBackupRoot = SaveBackups.standardRoot
    var savePrefixOverride: URL?
    /// The open cloud stream, or nil.
    @Published var stream: StreamSession?
    /// Product IDs (upper case) that the web player can stream.
    @Published var cloudProducts: Set<String> = []
    /// Games that stream through an edition: product ID -> cloud product ID.
    @Published var cloudEditions: [String: String] = [:]
    /// Product IDs that were checked for a cloud edition in this session.
    var cloudEditionChecked: Set<String> = []
    /// The web view of the open stream. Not in demo mode or snapshots.
    var streamWeb: StreamWebController?
    @Published var downloadIndex = 0
    /// Settings: the category list on the left, the rows of one category on the right.
    @Published var settingsCategory = 0
    @Published var settingsFocus: SettingsFocus = .categories
    @Published var settingsIndex = 0          // The row in the current category
    @Published var gameSettingsCategory: GameSettingsCategory = .runtime
    @Published var gameSettingsFocus: SettingsFocus = .categories
    @Published var gameSettingsIndex = 0      // The row in the current category
    /// The focused row of the Compatibility page (compatibilityRows).
    @Published var compatibilityIndex = 0
    @Published var compatibilityScores = CompatibilityScores()
    /// The last scores from the service, without the scores of this Mac (showScores).
    var serviceScores = CompatibilityScores()
    /// The focused section of the page with the changes; the last row opens the recipe file.
    @Published var changesIndex = 0
    @Published var reportDraft = GameReportDraft()
    /// Nil: this build cannot send reports. Tests and demo mode replace it.
    var reportService = GameReportService.standard
    /// The report switches, and the reports that this Mac sent or declined.
    var reportSettings = GameReportSettings(defaults: .standard)
    /// The runtime of the last start of each game, for the question after the game.
    var playRuntime: [String: String] = [:]
    let updateChecker = UpdateChecker()
    @Published var appUpdate: AppUpdateState = .idle
    var updateTimer: Timer?
    @Published var gameUpdates: [String: GameUpdate] = [:]
    /// The game whose Check for updates row runs now.
    @Published var checkingGameUpdate: String?
    @Published var installedVersions: [String: String] = [:]
    var lastGameUpdateCheck: Date?

    let shortcuts = Shortcut.all
    let libraryColumns = 6
    let recentCount = 8
    let market = Locale.current.region?.identifier.uppercased() ?? "US"
    let downloads = DownloadManager()
    let launcher = GameLauncher()
    var playHistory = PlayHistory()

    private var cli: XodusCLI?
    var backendCLI: XodusCLI? { cli }
    private(set) var demo = false
    private var toastTask: Task<Void, Never>?
    /// From the start arguments (--play, --install). Nil after it ran.
    var startAction = StartAction.parse(CommandLine.arguments)
    /// The add-ons (DLC) with access, by game product ID. From the last online library.
    private(set) var addOns: [String: [AddOn]] = [:]
    /// Add-ons that have no PC package (only a license). They need no download.
    private var addOnsWithoutPackage = Set<String>()
    private var addOnSync: Task<Void, Never>?

    init() {
        downloads.market = market
        downloads.onChange = { [weak self] in self?.syncDownloads() }
        downloadTasks = downloads.tasks
        launcher.market = market
        launcher.onChange = { [weak self] in self?.syncPlayState() }
        launcher.onFinish = { [weak self] id, error in
            guard let self else { return }
            if let error { self.showToast(error, seconds: 10) }
            let before = self.playBaseline.removeValue(forKey: id)
            let watcher = self.achievementWatcher
            self.achievementWatcher = nil
            if let startedAt = self.playStarted.removeValue(forKey: id) {
                self.learnOfflineLicense(gameID: id, startedAt: startedAt)
            }
            self.askForReport(gameID: id, ran: self.launcher.gameRan)
            Task {
                await self.uploadSavesAfterGame(id)
                await watcher?.stop()
                await self.checkNewAchievements(gameID: id, before: before, announced: watcher?.announced.count ?? 0)
                self.reloadAfterReconnect()
            }
        }
        downloads.onFinished = { [weak self] task in self?.downloadFinished(task) }
        notifications = notificationStore.items
    }

    var screen: Screen { stack.last ?? .home }

    /// True when B / Back does something: a dialog, a card, a search text, or a screen to leave.
    var canGoBack: Bool {
        guard account == .ready else { return false }
        return stack.count > 1 || installPrompt != nil || friendCard != nil || statusPanel != nil
    }

    private var unityCache: [String: Bool] = [:]
    private var stubCache: [String: GameStub?] = [:]

    /// Installed Unity games get a hint about the full-screen mode on their page.
    /// The cloud save state of a game; nil without a title ID.
    func cloudSaveStatus(for game: Game) -> CloudSaveStatus? {
        if demo {
            if game.id == games.first?.id { return .synced(Date().addingTimeInterval(-3600)) }
            if game.id == games.dropFirst().first?.id {
                return .conflict(local: Date().addingTimeInterval(-7200), cloud: Date().addingTimeInterval(-86400))
            }
            return .noSaves
        }
        guard let titleId = game.titleId else { return nil }
        return CloudSaveStatus.read(titleId: titleId, prefix: savePrefix(for: game))
    }

    /// The stub of a launcher game (GameStub), for an installed game, or nil.
    func gameStub(_ game: Game) -> GameStub? {
        guard let path = downloads.installs[game.id]?.path, downloads.missingDrive(path) == nil else { return nil }
        if let known = stubCache[path] { return known }
        let stub = GameStub.detect(in: URL(fileURLWithPath: path))
        stubCache[path] = .some(stub)
        return stub
    }

    /// Whether the installed game starts through Easy Anti-Cheat (start_protected_game.exe).
    func usesEasyAntiCheat(_ game: Game) -> Bool {
        guard let path = downloads.installs[game.id]?.path else { return false }
        let folder = URL(fileURLWithPath: path)
        return GameConfig.executable(in: folder).flatMap { GameConfig.easyAntiCheatTarget(in: folder, exe: $0) } != nil
    }

    func isUnityGame(_ game: Game) -> Bool {
        guard let path = downloads.installs[game.id]?.path else { return false }
        if let known = unityCache[path] { return known }
        let unity = UnityGame.detect(in: URL(fileURLWithPath: path)) != nil
        unityCache[path] = unity
        return unity
    }

    /// The home row, like on the Xbox: downloads first, then the games that the
    /// account played last, then installed games, then the rest by name.
    var recent: [Game] {
        Array(Self.recentOrder(games).prefix(recentCount))
    }

    nonisolated static func recentOrder(_ games: [Game]) -> [Game] {
        func rank(_ g: Game) -> Int {
            if case .downloading = g.installState { return 0 }
            if g.lastPlayed != nil { return 1 }
            return g.installState == .installed ? 2 : 3
        }
        // `games` is sorted by title, and the sort is stable, so equal ranks keep that order.
        return games.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            if ra == 1, let da = a.element.lastPlayed, let db = b.element.lastPlayed, da != db { return da > db }
            return a.offset < b.offset
        }.map(\.element)
    }

    var libraryGames: [Game] { games(in: libraryFilter) }

    func games(in filter: LibraryFilter) -> [Game] {
        let found = gamesWithScoreOne(in: filter)
        return hideScoreOne ? found.filter { !hasScoreOne($0) } : found
    }

    /// The games of a filter and the search, before the switch hides the games with a 1.
    private func gamesWithScoreOne(in filter: LibraryFilter) -> [Game] {
        let filtered: [Game]
        switch filter {
        case .all: filtered = games
        case .owned: filtered = games.filter { $0.access != .gamePass }
        case .gamePass: filtered = games.filter { $0.access == .gamePass }
        case .installed: filtered = games.filter { $0.installState != .notInstalled }
        }
        let query = librarySearch.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return filtered }
        return filtered.filter { Self.matches($0, query) }
    }

    /// True when the tile shows a 1: from player reports, or because iOdus cannot run the game.
    func hasScoreOne(_ game: Game) -> Bool { tileScore(for: game).map { $0.score <= 1 } ?? false }

    /// True when the page is empty only because the switch hides its games.
    var scoreOneHidesAll: Bool {
        hideScoreOne && libraryGames.isEmpty && !gamesWithScoreOne(in: libraryFilter).isEmpty
    }

    func toggleHideScoreOne() {
        hideScoreOne.toggle()
        libraryIndex = 0
        if !demo { AppSettings.hideScoreOne = hideScoreOne }
    }

    /// Search in the title and the publisher, without case and accents.
    nonisolated static func matches(_ game: Game, _ query: String) -> Bool {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return query.split(separator: " ").allSatisfy { word in
            game.title.range(of: word, options: options) != nil
                || game.publisher.range(of: word, options: options) != nil
        }
    }

    var isTyping: Bool {
        guard account == .ready, setup == nil, installPrompt == nil, friendCard == nil, statusPanel == nil else { return false }
        switch screen {
        case .library: return libraryFocus == .search
        case .store: return storeFocus == .search
        case .conversation: return true
        case .reportGame: return reportDraft.row == .notes
        default: return false
        }
    }

    func type(_ text: String) {
        guard isTyping, stream == nil else { return }
        if case .conversation = screen {
            if chatDraft.count + text.count <= Self.maxMessageLength { chatDraft += text }
            return
        }
        if case .reportGame = screen {
            typeReportNotes(text)
            return
        }
        if screen == .store {
            setStoreSearch(storeSearch + text)
        } else {
            librarySearch += text
            libraryIndex = 0
        }
    }

    /// Delete key: remove one character while typing, else go back.
    func deleteKey() {
        guard stream == nil else { return }
        if isTyping {
            if case .conversation = screen {
                if !chatDraft.isEmpty { chatDraft.removeLast() }
                return
            }
            if case .reportGame = screen {
                if !reportDraft.notes.isEmpty, !reportDraft.sending { reportDraft.notes.removeLast() }
                return
            }
            if screen == .store {
                if !storeSearch.isEmpty { setStoreSearch(String(storeSearch.dropLast())) }
            } else if !librarySearch.isEmpty {
                librarySearch.removeLast()
                libraryIndex = 0
            }
            return
        }
        back()
    }

    /// Y, "/", or Cmd+F: go to the search box.
    func focusSearch() {
        guard account == .ready, setup == nil, installPrompt == nil, friendCard == nil, stream == nil else { return }
        switch screen {
        case .library: libraryFocus = .search
        case .store: storeFocus = .search
        case .home: openLibrarySearch()
        case .downloads: cycleDownloadLimit()   // Y on Downloads: the next speed limit
        case .gameFolders:
            if let folder = focusedGameFolder { showGameFolder(folder) }
        default: break
        }
    }

    /// The next download speed limit, for running downloads too.
    func cycleDownloadLimit() {
        AppSettings.downloadLimitKiB = AppSettings.nextDownloadLimit(after: AppSettings.downloadLimitKiB)
        downloads.applyDownloadLimit()
        objectWillChange.send()
    }

    /// The search box of the top bar on the home screen: open the library with the search active.
    func openLibrarySearch() {
        openLibrary()
        libraryFocus = .search
    }

    func tapSearch() { focusSearch() }

    func clearSearch() {
        librarySearch = ""
        libraryIndex = 0
    }

    func setLibraryFilter(_ filter: LibraryFilter) {
        guard filter != libraryFilter else { return }
        libraryFilter = filter
        libraryIndex = 0
    }

    /// LB / RB and X: the previous or the next filter.
    /// LB / RB: the library filter, or the tab of the Social page.
    func shoulder(_ delta: Int) {
        guard account == .ready, setup == nil, installPrompt == nil, friendCard == nil, statusPanel == nil, stream == nil else { return }
        switch screen {
        case .library: shiftLibraryFilter(delta)
        case .friends, .messages: switchSocialTab(to: screen == .friends ? .messages : .friends)
        default: break
        }
    }

    func shiftLibraryFilter(_ delta: Int) {
        guard account == .ready, installPrompt == nil, screen == .library else { return }
        let all = LibraryFilter.allCases
        let index = (all.firstIndex(of: libraryFilter)! + delta + all.count) % all.count
        setLibraryFilter(all[index])
    }

    /// The game that the home background shows.
    var focusedHomeGame: Game? {
        guard homeRow == 0, homeIndex[0] < recent.count else { return nil }
        return recent[homeIndex[0]]
    }

    var focusedDownload: DownloadTask? {
        downloadIndex < downloadTasks.count ? downloadTasks[downloadIndex] : nil
    }

    func game(_ id: Game.ID) -> Game? { games.first { $0.id == id } }

    // MARK: - Account and library

    func startDemo() {
        demo = true
        hideScoreOne = false
        UserDefaults.standard.removePersistentDomain(forName: "iodus-demo")
        if let defaults = UserDefaults(suiteName: "iodus-demo") { reportSettings = GameReportSettings(defaults: defaults) }
        // Demo mode and tests never send a report.
        reportService = GameReportService(key: "demo", load: { _ in throw GameReportError("Demo mode cannot send reports.") })
        reportService?.installIDFile = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-demo-report-id")
        // Demo mode and tests never read the real Runtimes folder.
        runtimes = [.standard]
        games = MockLibrary.games
        cloudProducts = Set(MockLibrary.games.prefix(2).map { $0.id.uppercased() })
        gamertag = "Player One"
        accountName = "player.one@example.com"
        gamerscore = 48_215
        controllers = [ControllerStatus(id: "1", name: "Xbox Wireless Controller", battery: 0.72, charging: false)]
        network = NetworkStatus(kind: .wifi, xboxLive: .reachable, checkedAt: Date())
        seenMessages = SeenMessages(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("iodus-demo-seen-\(UUID().uuidString).json"))
        inbox = MockLibrary.inbox
        inboxState = .ready
        conversations[MockLibrary.friends[0].xuid] = MockLibrary.chat
        conversationState = .ready
        notificationStore = NotificationStore(file: FileManager.default.temporaryDirectory
            .appendingPathComponent("iodus-demo-notifications-\(UUID().uuidString).json"))
        notifications = MockLibrary.notifications
        friends = Friend.sorted(MockLibrary.friends)
        friendsState = .ready
        friendsLoadedAt = Date()
        storeRows = MockLibrary.storeRows
        storeIndex = storeRows.map { _ in 0 }
        storeState = .ready
        storeLoadedAt = Date()
        for row in storeRows { for item in row.items { storeItems[item.id] = item } }
        backendInfo = BackendInfo(version: "xodus-cli 0.1.0", source: "Xodus 53ea781 · Nexus patches 0.2.14 (76)",
                                  path: "~/projects/iodus-xodus/target/release/xodus-cli")
        account = .ready
    }

    func start() async {
        guard !demo else { return }
        guard let cli = XodusCLI.locate() else {
            account = .failed(BackendError.cliNotFound.localizedDescription)
            return
        }
        self.cli = cli
        Task { await loadCloudGames() }
        Task { await GameRecipes.refresh() }
        Task { await refreshCompatibilityScores() }
        downloads.cli = cli
        downloads.removeOldMoves()
        launcher.cli = cli
        if setup == nil { checkSetupAtStart() }
        account = .checking
        Task { backendInfo = await BackendInfo.read(cli) }
        do {
            let status = try await cli.account()
            accountName = status.username ?? ""
            if status.stored {
                await loadAccount()
            } else {
                account = .signedOut
            }
        } catch {
            account = .failed(error.localizedDescription)
        }
    }

    func signIn() async {
        guard let cli, account != .signingIn else { return }
        account = .signingIn
        // The CLI opens its own window. In a full-screen space, that window is hidden.
        if let window = NSApp.windows.first, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
        do {
            try await cli.login()
            NSApp.activate(ignoringOtherApps: true)
            accountName = (try? await cli.account())?.username ?? ""
            await loadAccount()
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            account = .failed(error.localizedDescription)
        }
    }

    func retry() async {
        await start()
    }

    /// True when the failure is a stored sign-in that Microsoft refuses, for
    /// example an old sign-in of another Xodus-based app (issue #5). Then only
    /// a new sign-in helps, and "Try again" repeats the same failure.
    var accountNeedsSignIn: Bool {
        guard case .failed(let message) = account else { return false }
        return Self.isSignInFailure(message)
    }

    static func isSignInFailure(_ message: String) -> Bool {
        message.contains("ticket-interaction-required") || message.contains("ticket-refused")
    }

    /// Removes the refused sign-in (the device registration stays) and opens
    /// the Microsoft sign-in window.
    func signInAgain() async {
        guard let cli else { return }
        try? await cli.logoutAccount()
        accountName = ""
        account = .signedOut
        await signIn()
    }

    func loadAccount() async {
        guard let cli else { return }
        account = .loading
        libraryFromCache = false
        // The profile is optional. A failure must not stop the library.
        async let profileTask: Void = loadProfile(cli)
        let name = accountName
        // The history is optional too. Without it, the home row uses the install state.
        async let historyTask = try? cli.titleHistory(account: name)
        do {
            let library = try await cli.library(market: market)
            let access = LibraryRules.accessByProduct(library.entitlements)
            let catalog = Catalog(session: ImageStore.shared.session)
            let products = try await catalog.products(ids: Array(access.keys), market: market)
            let shown = LibraryRules.withoutDuplicates(access, products: products)
            games = shown.compactMap { id, access -> Game? in
                guard let product = products[id], product.kind == "Game" else { return nil }
                return Game(id: id, title: product.title, publisher: product.publisher ?? "",
                            tileArt: product.tileArt, heroArt: product.heroArt, access: access,
                            installState: downloads.installState(for: id), titleId: product.titleId,
                            launcher: product.launcher, noPackage: product.noPackage)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            addOns = AddOnRules.byGame(access: access, products: products)
            if !name.isEmpty, let history = await historyTask {
                games = Self.applyHistory(history, to: games)
                titleHistory = history
                historyLoadedAt = Date()
                historyState = .ready
            }
            // Games that iOdus started are not in Microsoft's history yet.
            games = playHistory.merged(into: games)
            homeIndex = [0, 0]
            libraryIndex = 0
            account = .ready
            LibraryCache(account: name, games: games).save(to: libraryCacheFile)
            startMessagePolling()
            startUpdateChecks()
            syncAddOns()
            Task { await checkGameUpdatesIfDue() }
            runStartAction()
        } catch {
            // Without internet: show the library of the last online session.
            // A sign-in that Microsoft refuses stays an error.
            let message = error.localizedDescription
            var unreachable = !network.online
            if !unreachable, !Self.isSignInFailure(message) { unreachable = !(await NetworkMonitor.xboxLiveAnswers()) }
            if !(unreachable && !Self.isSignInFailure(message) && useStoredLibrary()) {
                account = .failed(message)
            }
        }
        await profileTask
    }

    /// Matches the title history to the library by the Xbox title ID, or by the name.
    nonisolated static func applyHistory(_ history: [PlayedTitle], to games: [Game]) -> [Game] {
        func key(_ name: String) -> String {
            String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        }
        var byTitle: [String: PlayedTitle] = [:], byName: [String: PlayedTitle] = [:]
        for item in history {
            if byTitle[item.titleId] == nil { byTitle[item.titleId] = item }
            if byName[key(item.name)] == nil { byName[key(item.name)] = item }
        }
        return games.map { game in
            var game = game
            guard let item = game.titleId.flatMap({ byTitle[$0] }) ?? byName[key(game.title)] else { return game }
            game.lastPlayed = item.lastPlayedDate
            if let current = item.currentGamerscore, let total = item.totalGamerscore, total > 0 {
                game.gamerscore = (current, total)
            }
            return game
        }
    }

    /// The gamerpic comes at 1080 px and shows at about 70. Shrunk once here with
    /// good resampling, so the small circle is not jagged.
    private static func avatarSized(_ image: NSImage, pixels: Int = 256) -> NSImage {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return image }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let small = NSImage(size: NSSize(width: pixels, height: pixels))
        small.addRepresentation(rep)
        return small
    }

    private func loadProfile(_ cli: XodusCLI) async {
        guard let profile = try? await cli.profile() else { return }
        gamertag = profile.gamertag
        if let dataURL = profile.gamerpicDataUrl,
           let comma = dataURL.firstIndex(of: ","),
           let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])) {
            gamerpic = NSImage(data: data).map { Self.avatarSized($0) }
        }
        // The gamerscore comes from the people profile, not from `profile`.
        if !accountName.isEmpty, let me = try? await cli.playerProfile(account: accountName) {
            gamerscore = me.gamerscoreValue
        }
    }

    // MARK: - Settings

    private func signOut() {
        guard cli != nil else { return }
        if playState != .idle {
            showToast("Stop the game before you sign out.")
            return
        }
        if downloadTasks.contains(where: { $0.status == .running || $0.status == .paused }) {
            showToast("Stop the download before you sign out.")
            return
        }
        var prompt = InstallPrompt(game: Game(id: "", title: "Sign out", publisher: ""))
        prompt.stage = .signOut
        prompt.focus = 1    // Cancel is the default
        installPrompt = prompt
    }

    private func confirmSignOut() {
        guard let cli else { return }
        Task {
            do {
                try await cli.logout()
                socialChannel?.stop()
                socialChannel = nil
                inboxTimer?.invalidate()
                inboxTimer = nil
                inbox = []
                conversations = [:]
                inboxChecked = false
                games = []
                gamertag = ""
                gamerpic = nil
                accountName = ""
                offlinePC = .unknown
                libraryFromCache = false
                LibraryCache.remove(libraryCacheFile)
                OfflineIdentities.remove(prefixes: runtimes.map(\.prefix))
                stack = [.home]
                account = .signedOut
            } catch {
                showToast(error.localizedDescription)
            }
        }
    }

    /// A on "Rescan game folders": add the games in the folders that have no record.
    func rescanInstallFolder() {
        guard !demo else {
            showToast("Demo mode cannot rescan the game folders.")
            return
        }
        let titles = Dictionary(games.map { ($0.id.uppercased(), $0.title) }, uniquingKeysWith: { first, _ in first })
        showToast(Self.rescanMessage(downloads.rescan(titles: titles)), seconds: 8)
    }

    nonisolated static func rescanMessage(_ result: DownloadManager.RescanResult) -> String {
        var parts: [String] = []
        let names = result.added.map(\.title)
        switch names.count {
        case 0: parts.append("iOdus found no new games.")
        case 1: parts.append("iOdus found 1 game: \(names[0]).")
        default: parts.append("iOdus found \(names.count) games: \(names.joined(separator: ", ")).")
        }
        if !result.copies.isEmpty {
            parts.append("Not added, because iOdus already uses another folder for the game: \(result.copies.joined(separator: ", ")).")
        }
        if !result.forgotten.isEmpty {
            parts.append("Removed from the list, because the folder is gone: \(result.forgotten.joined(separator: ", ")).")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Play

    private func syncPlayState() {
        let state = launcher.state
        if case .preparing(_, let step) = state, state != playState { showToast(step, seconds: 30) }
        if case .playing(let id) = state, playState != state {
            showToast("\(game(id)?.title ?? "The game") is running. Press View + Menu for the iOdus menu.", seconds: 6)
        }
        playState = state
        PerformanceOverlay.shared.update(playing: isPlaying, mode: overlayMode(for: playState.gameID))
    }

    /// The overlay of a game: its own choice, or the default from Settings.
    func overlayMode(for gameID: Game.ID?) -> PerformanceOverlayMode {
        gameID.flatMap { gameOptions.options($0).overlay } ?? AppSettings.performanceOverlay
    }

    var isPlaying: Bool {
        if case .playing = playState { return true }
        return false
    }

    /// Stops the running game in the normal way ("Close game" in the guide menu).
    func stopRunningGame() {
        guard case .playing(let id) = playState, let game = game(id) else { return }
        playOrStop(game)
    }

    func playOrStop(_ game: Game, saveSync: SaveSync? = nil) {
        if playState.gameID == game.id {
            if case .playing = playState {
                launcher.stop()
                showToast("Stopping \(game.title)…")
            }
            return
        }
        if playState != .idle {
            showToast("Another game is running. Stop it first.")
            return
        }
        if uploadingSaves != nil {
            showToast("iOdus is uploading a save. Try again in a moment.")
            return
        }
        if installingVCRuntime {
            showToast("The Visual C++ runtime is installing. Try again in a moment.")
            return
        }
        guard !demo else {
            showToast("Demo mode cannot start games.")
            return
        }
        guard let path = downloads.installs[game.id]?.path else { return }
        if let drive = downloads.missingDrive(path) {
            showToast("\(game.title) is on the drive \(drive). Connect the drive, then try again.", seconds: 6)
            return
        }
        if let move = downloads.move, move.productId == game.id {
            showToast("iOdus moves \(game.title) now (\(move.percent)%). You can play it after the move.", seconds: 6)
            return
        }
        if case .downloading = downloads.installState(for: game.id) {
            showToast("An update of \(game.title) is in the download list. You can play it after the update.", seconds: 6)
            return
        }
        // The player removed a stopped update from the list, but some game files are new already.
        if UpdateFiles.isIncomplete(path) {
            showToast("The update of \(game.title) is not complete. Complete it to play the game.", seconds: 6)
            requestUpdate(game)
            return
        }
        // A starter for another launcher (STEEP: Ubisoft Connect) cannot run here.
        if let stub = gameStub(game) {
            showToast(stub.note(for: game.title), seconds: 7)
            return
        }
        if !hasReadyRuntime || RosettaStatus.detect() == .missing, openSetup() {
            return
        }
        if let reason = runtimeInstallBlock(game) {
            showToast(reason, seconds: 6)
            return
        }
        // Without internet, only a game with a valid offline license can start.
        let offline = !network.online
        if offline, let problem = offlineStartProblem(for: game, saveSync: saveSync) {
            showToast(problem, seconds: 8)
            return
        }
        if !offline, saveSync == nil, askForRuntimeUpdate(game) { return }
        if !offline, saveSync == nil, case .conflict(let local, let cloud) = cloudSaveStatus(for: game) {
            var prompt = InstallPrompt(game: game)
            prompt.stage = .saveConflict(local: local, cloud: cloud)
            installPrompt = prompt
            return
        }
        if saveSync == .download, let titleId = game.titleId {
            do {
                try CloudSaveStatus.backup(titleId: titleId, prefix: savePrefix(for: game), into: saveBackupRoot)
            } catch {
                showToast("iOdus could not back up the Mac save, so it did not download the cloud save. \(error.localizedDescription)", seconds: 6)
                return
            }
        }
        if let index = games.firstIndex(where: { $0.id == game.id }) { games[index].lastPlayed = Date() }
        playHistory.record(game.id)
        if let titleId = game.titleId {
            playBaseline[game.id] = titleHistory.first { $0.titleId == titleId }
                ?? PlayedTitle(titleId: titleId, name: game.title, lastPlayed: nil, currentGamerscore: 0,
                               totalGamerscore: nil, achievementsUnlocked: 0)
        }
        let runtime = runtime(for: game)
        var options = gameOptions.options(game.id)
        if let metal = TestSwitches.metalBackend() { options.metalBackend = metal }
        // The button changes to "Starting…" now; the start itself takes a moment.
        guard launcher.reserve(id: game.id, title: game.title) else { return }
        playStarted[game.id] = Date()
        playRuntime[game.id] = runtime.id
        launcher.accountKey = accountName.isEmpty ? nil : LibraryCache.key(accountName)
        Task { await launcher.play(id: game.id, title: game.title, folder: URL(fileURLWithPath: path), saveSync: saveSync,
                                   using: runtime, options: options, overlay: overlayMode(for: game.id),
                                   offline: offline) }
        // Achievements and the save state come from Xbox Live.
        guard !offline else { return }
        startAchievementWatcher(for: game)
        if saveSync == nil { watchForSaveConflict(game) }
    }

    /// Many games write the save when the player quits, and then end at once.
    /// The upload in the game process then cannot finish. If a save waits,
    /// the runtime helper uploads it now, not at the next start.
    func uploadSavesAfterGame(_ id: String) async {
        guard !demo, let game = game(id), case .waiting = cloudSaveStatus(for: game),
              let path = downloads.installs[id]?.path else { return }
        guard network.online else {
            showToast("The save of \(game.title) stays on this Mac. It uploads at the next online start.", seconds: 6)
            return
        }
        uploadingSaves = id
        showToast("Uploading the save of \(game.title)…", seconds: 120)
        let line = await launcher.syncSaves(folder: URL(fileURLWithPath: path))
        uploadingSaves = nil
        switch cloudSaveStatus(for: game) {
        case .synced?:
            showToast("The save of \(game.title) is in the cloud.")
        case .conflict?:
            showToast("Save conflict in \(game.title). Choose a save at the next start.", seconds: 8)
        default:
            showToast("The save of \(game.title) did not upload. It uploads at the next start.", seconds: 6)
            if let line { NSLog("iOdus save sync: %@", line) }
        }
        objectWillChange.send()
    }

    /// The runtime finds a conflict at the start of the game. Then the game uses
    /// the Mac save, and nothing uploads. Tell the player while the game runs.
    private func watchForSaveConflict(_ game: Game) {
        Task {
            try? await Task.sleep(for: .seconds(45))
            guard playState.gameID == game.id, case .conflict = cloudSaveStatus(for: game) else { return }
            let text = "The cloud save and the Mac save of \(game.title) are different. This session does not upload. Quit the game, then choose a save at the next start."
            showToast("Save conflict in \(game.title). Quit to choose a save.", seconds: 8)
            notify(AppNotification(date: Date(), kind: .info, title: "Save conflict: \(game.title)", detail: text,
                                   action: .openGame(game.id)))
        }
    }

    /// Runtimes page, X: make the Wine prefix of a runtime again with the current runtime DLLs.
    func prepareRuntime(_ runtime: GameRuntime) {
        guard playState == .idle else {
            showToast("Stop the game first.")
            return
        }
        if runtime.id == GameRuntime.gptkID, !GPTKRelease.pinned.isInstalled(in: setupRoot), openSetup() { return }
        if let problem = runtime.problem {
            showToast(problem, seconds: 8)
            return
        }
        showToast("Preparing \(runtime.displayName)…", seconds: 60)
        Task {
            do {
                try await runtime.prepare { _ in }
                showToast("The game runtime is ready.")
            } catch {
                showToast(error.localizedDescription, seconds: 8)
            }
            objectWillChange.send()
        }
    }

    /// Settings: the default runtime.
    var runtimeStatus: [String] {
        let runtime = defaultRuntime
        var lines = ["Default: \(runtime.displayName) with D3DMetal"
                     + (runtimes.count > 1 ? " · \(runtimes.count) runtimes installed" : "")]
        if let problem = runtime.problem { return lines + [problem] }
        lines.append(runtime.isPrepared ? "Prefix ready: " + runtime.prefix.path
                        .replacingOccurrences(of: NSHomeDirectory(), with: "~")
                     : "The prefix is prepared at the first game start")
        return lines
    }

    // MARK: - Downloads

    private func syncDownloads() {
        downloadTasks = downloads.tasks
        downloadIndex = min(downloadIndex, max(0, downloadTasks.count - 1))
        for i in games.indices {
            let state = downloads.installState(for: games[i].id)
            if games[i].installState != state { games[i].installState = state }
        }
    }

    /// The largest add-on download that starts without a question (2 GB).
    nonisolated static let addOnAutoLimit: Int64 = 2_000_000_000

    /// Adds the missing add-on packages of the installed games to the download
    /// queue. Each add-on gets one public Store request ("resolve-package"). An
    /// add-on that is only a license needs no download. A larger add-on than
    /// `addOnAutoLimit` is not queued: a game can have add-ons of 100 GB.
    func syncAddOns() {
        guard !demo, let cli, addOnSync == nil else { return }
        let work = games.filter {
            guard let install = downloads.installs[$0.id] else { return false }
            return install.parentId == nil && downloads.missingDrive(install.path) == nil
        }
            .compactMap { game -> (Game, [AddOn])? in
                let missing = (addOns[game.id] ?? []).filter {
                    !downloads.hasAddOn($0.id) && !addOnsWithoutPackage.contains($0.id)
                }
                return missing.isEmpty ? nil : (game, missing)
            }
        guard !work.isEmpty else { return }
        let market = market
        addOnSync = Task { [weak self] in
            defer { self?.addOnSync = nil }
            for (game, missing) in work {
                var queued = 0, large: [String] = []
                for addOn in missing {
                    guard let plan = try? await cli.resolvePackage(addOn.id, market: market, includeDLC: true),
                          let self else { continue }
                    guard let choice = plan.addOnChoice(parent: game.id) else {
                        self.addOnsWithoutPackage.insert(addOn.id)
                        continue
                    }
                    if (choice.downloadBytes ?? 0) > Self.addOnAutoLimit {
                        // Ask only one time in a session.
                        self.addOnsWithoutPackage.insert(addOn.id)
                        large.append(addOn.title)
                    } else if self.downloads.enqueueAddOn(addOn, gameId: game.id, choice: choice) {
                        queued += 1
                    }
                }
                if queued > 0 {
                    self?.showToast("\(queued) add-on\(queued == 1 ? "" : "s") for \(game.title) \(queued == 1 ? "is" : "are") in the download queue.", seconds: 4)
                }
                if !large.isEmpty {
                    self?.notify(AppNotification(
                        date: Date(), kind: .downloadFailed,
                        title: "\(game.title) has add-ons larger than 2 GB",
                        detail: "iOdus does not download these yet: \(large.joined(separator: ", ")).",
                        action: .openGame(game.id)))
                }
            }
        }
    }

    private func requestInstall(_ game: Game) {
        guard let cli else {
            showToast("Downloads need a signed-in account.")
            return
        }
        var prompt = InstallPrompt(game: game)
        if let task = downloads.task(game.id), task.status != .complete {
            // A stopped download continues in its folder.
            prompt.destination = Self.shortPath(task.destination)
            prompt.freeBytes = Bytes.freeSpace(at: URL(fileURLWithPath: task.destination))
        } else if let folder = downloads.availableFolders.first {
            setFolder(folder, of: &prompt)
        } else {
            showToast("The drive of the game folder is not connected.", seconds: 6)
            return
        }
        installPrompt = prompt
        Task {
            do {
                let plan = try await cli.resolvePackage(game.id, market: market)
                guard installPrompt?.game.id == game.id else { return }
                if let choice = plan.gameChoice {
                    installPrompt?.stage = .ready(choice)
                } else {
                    installPrompt?.stage = .failed("This game has no PC package that Xodus can install.")
                }
            } catch {
                guard installPrompt?.game.id == game.id else { return }
                installPrompt?.stage = .failed(error.localizedDescription)
            }
        }
    }

    private func confirmPrompt() {
        guard let prompt = installPrompt else { return }
        switch prompt.stage {
        case .restoreBackup(let backup):
            installPrompt = nil
            if prompt.focus == 0 { restoreBackup(backup, game: prompt.game) }
            return
        case .deleteBackup(let backup):
            installPrompt = nil
            if prompt.focus == 0 { deleteBackup(backup) }
            return
        case .uninstall:
            installPrompt = nil
            if prompt.focus == 0 { uninstallGame(prompt.game) }
            return
        case .move:
            installPrompt = nil
            if prompt.focus == 0, let folder = prompt.folder { moveGame(prompt.game, to: folder) }
            return
        case .stopMove:
            installPrompt = nil
            if prompt.focus == 0 { downloads.stopMove() }
            return
        case .runtimeUpdate(let download, _):
            installPrompt = nil
            switch prompt.focus {
            case 0: updateRuntime(download)
            case 1:
                skippedRuntimeUpdates.insert(download.releaseKey)
                playOrStop(prompt.game)
            default: break
            }
            return
        case .askReport(let runtimeID):
            installPrompt = nil
            if prompt.focus == 0 { openReport(prompt.game, runtimeID: runtimeID) }
            if prompt.focus == 2 { reportSettings.add(game: prompt.game.id, runtime: runtimeID, to: .declined) }
            return
        case .offlinePC:
            installPrompt = nil
            if prompt.focus == 0 { makeOfflinePC() }
            return
        case .signOut:
            installPrompt = nil
            if prompt.focus == 0 { confirmSignOut() }
            return
        case .update(let choice, let update):
            installPrompt = nil
            if prompt.focus == 0 { startUpdate(prompt.game, choice: choice, update: update) }
            return
        default: break
        }
        if case .saveConflict = prompt.stage {
            installPrompt = nil
            switch prompt.focus {
            case 0: playOrStop(prompt.game, saveSync: .download)
            case 1: playOrStop(prompt.game, saveSync: .upload)
            default: break
            }
            return
        }
        guard prompt.focus == 0, case .ready(let choice) = prompt.stage else {
            installPrompt = nil
            return
        }
        installPrompt = nil
        downloads.enqueue(game: prompt.game, choice: choice, folder: prompt.folder)
        showToast("\(prompt.game.title) is in the download queue.")
    }

    func showToast(_ text: String, seconds: Double = 3) {
        toast = text
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { toast = nil }
        }
    }

    // MARK: - Input

    func move(_ direction: Direction) {
        if stream != nil {
            if stream?.menuOpen == true { stream?.moveMenu(direction) }
            return
        }
        if statusPanel == .notifications {
            moveNotifications(direction)
            return
        }
        guard account == .ready, statusPanel == nil else { return }
        if setup != nil {
            moveSetup(direction)
            return
        }
        if installPrompt != nil {
            let count = installPrompt?.buttonCount ?? 2
            if direction == .left { installPrompt?.focus = max(0, (installPrompt?.focus ?? 0) - 1) }
            if direction == .right { installPrompt?.focus = min(count - 1, (installPrompt?.focus ?? 0) + 1) }
            if direction == .up { changeInstallFolder(by: -1) }
            if direction == .down { changeInstallFolder(by: 1) }
            return
        }
        switch screen {
        case .home: moveHome(direction)
        case .library: moveLibrary(direction)
        case .downloads: moveDownloads(direction)
        case .settings: moveSettings(direction)
        case .friends: moveFriends(direction)
        case .store: moveStore(direction)
        case .storeItem: moveStoreItem(direction)
        case .achievements: moveAchievements(direction)
        case .messages: moveMessages(direction)
        case .conversation: break
        case .achievementHub: moveHub(direction)
        case .detail: moveDetail(direction)
        case .saveBackups: moveBackups(direction)
        case .gameFolders: moveGameFolders(direction)
        case .runtimes: moveRuntimes(direction)
        case .gameSettings: moveGameSettings(direction)
        case .compatibility(let id):
            guard let game = game(id) else { return }
            moveCompatibility(direction, game: game)
        case .compatibilityChanges(let id):
            guard let game = game(id) else { return }
            let last = compatibilityReport(for: game).sections.count - (GameCompat.recipe(id) == nil ? 1 : 0)
            switch direction {
            case .up: changesIndex = max(0, changesIndex - 1)
            case .down: changesIndex = min(max(0, last), changesIndex + 1)
            default: break
            }
        case .reportGame: moveReport(direction)
        }
    }

    func confirm() {
        if stream != nil {
            if stream?.menuOpen == true { chooseStreamMenu() }
            return
        }
        switch account {
        case .signedOut: Task { await signIn() }; return
        case .failed:
            Task { if accountNeedsSignIn { await signInAgain() } else { await retry() } }
            return
        case .ready: break
        default: return
        }
        if installPrompt != nil {
            confirmPrompt()
            return
        }
        if let panel = statusPanel {
            // A on the network panel checks again; on other panels A closes.
            switch panel {
            case .network: NetworkMonitor.shared.checkXboxLive()
            case .notifications: openNotification(notificationIndex)
            case .controllers: statusPanel = nil
            }
            return
        }
        if setup != nil {
            confirmSetup()
            return
        }
        if let card = friendCard {
            messageFriend(card.friend)
            return
        }
        switch screen {
        case .home:
            if homeRow == 0 {
                let i = homeIndex[0]
                if i < recent.count { openDetail(recent[i].id) } else { openLibrary() }
            } else {
                open(shortcut: shortcuts[homeIndex[1]])
            }
        case .library:
            switch libraryFocus {
            case .search:
                libraryFocus = libraryGames.isEmpty ? .filters : .grid
                return
            case .filters:
                if !libraryGames.isEmpty { libraryFocus = .grid }
                return
            case .hideScoreOne:
                toggleHideScoreOne()
                return
            case .grid:
                break
            }
            let list = libraryGames
            if libraryIndex < list.count { openDetail(list[libraryIndex].id) }
        case .downloads:
            if let task = focusedDownload { downloads.toggle(task.id) }
        case .settings:
            guard let row = focusedSettingsRow else {
                // A on a category: go into its rows.
                settingsFocus = .rows
                settingsIndex = 0
                return
            }
            switch row {
            case .account: signOut()
            case .offlinePC: offlinePCAction()
            case .installFolder: openGameFolders()
            case .rescan: rescanInstallFolder()
            case .downloadLimit: cycleDownloadLimit()
            case .runtime: openRuntimes(gameID: nil)
            case .vcRuntime: installVCRuntime()
            case .fullScreen:
                AppSettings.startFullScreen.toggle()
                objectWillChange.send()
            case .performance:
                let old = overlayMode(for: playState.gameID)
                AppSettings.performanceOverlay = AppSettings.performanceOverlay.next
                overlayChanged(from: old)
            case .appUpdate:
                switch appUpdate {
                case .available: installAppUpdate()
                case .failed: openReleasePage()
                case .idle, .upToDate: checkForUpdatesNow()
                default: break
                }
            case .releaseNotes: openReleasePage()
            case .updates:
                updateChecker.enabled.toggle()
                objectWillChange.send()
                if updateChecker.enabled { Task { await checkForUpdates(force: true) } }
            case .prereleases:
                updateChecker.prereleases.toggle()
                objectWillChange.send()
                // A new check finds a pre-release now, or forgets it when the switch is off.
                checkForUpdatesNow()
            case .askReport:
                reportSettings.ask.toggle()
                objectWillChange.send()
            case .reportAnyGame:
                reportSettings.anyGame.toggle()
                objectWillChange.send()
            case .exportLogs: exportLogs()
            case .support: NSWorkspace.shared.open(Self.supportURL)
            default: break
            }
        case .friends:
            openFriendCard()
        case .store:
            confirmStore()
        case .storeItem(let id):
            confirmStoreItem(id)
        case .achievements:
            break
        case .messages:
            openSelectedConversation()
        case .conversation:
            sendDraft()
        case .achievementHub:
            openHubTitle()
        case .detail(let id):
            guard let game = game(id), storeMedia == nil else { return }
            if let i = detailMediaIndex {
                storeMedia = i
                return
            }
            if let i = playMenuIndex {
                playMenuIndex = nil
                detailAction(Self.playMenuActions[i], game: game)
                return
            }
            let actions = detailActions(for: game)
            guard detailIndex < actions.count else { return }
            detailAction(actions[detailIndex], game: game)
        case .gameFolders: confirmGameFolder()
        case .saveBackups(let id):
            requestRestore(gameID: id)
        case .runtimes:
            chooseRuntime()
        case .gameSettings(let id):
            guard let game = game(id) else { return }
            guard let row = focusedGameSettingsRow else {
                // A on a category: go into its rows.
                gameSettingsFocus = .rows
                gameSettingsIndex = 0
                return
            }
            chooseGameSetting(row, game: game)
        case .compatibility(let id):
            if let game = game(id) { confirmCompatibility(game) }
        case .compatibilityChanges(let id):
            guard let game = game(id), changesIndex == compatibilityReport(for: game).sections.count,
                  let url = recipeSourceURL else { return }
            NSWorkspace.shared.open(url)
        case .reportGame(let id):
            if let game = game(id) { confirmReport(game) }
        }
    }

    /// Settings > About > Support iOdus.
    static let supportURL = URL(string: "https://ko-fi.com/burghr")!

    func back() {
        if stream != nil {
            if stream?.menuOpen == true { stream?.menuOpen = false }
            return
        }
        guard account == .ready else { return }
        if installPrompt != nil {
            installPrompt = nil
            return
        }
        if statusPanel != nil {
            statusPanel = nil
            return
        }
        if setup != nil { return }
        if friendCard != nil {
            friendCard = nil
            return
        }
        // In a search box, B or Escape first clears the text, then leaves the box.
        // A conversation and a report keep their draft and go back at once.
        if isTyping, case .conversation = screen {
            stack.removeLast()
            return
        }
        if isTyping, case .reportGame = screen {
            stack.removeLast()
            return
        }
        if isTyping {
            if screen == .store {
                if !storeSearch.isEmpty { setStoreSearch("") } else { storeFocus = storeBrowse == nil ? .rows : .results }
            } else if !librarySearch.isEmpty {
                clearSearch()
            } else {
                libraryFocus = .filters
            }
            return
        }
        // Settings: B in the rows goes back to the category list first.
        if screen == .settings, settingsFocus == .rows {
            settingsFocus = .categories
            return
        }
        if case .gameSettings = screen, gameSettingsFocus == .rows {
            gameSettingsFocus = .categories
            return
        }
        // B on a "See all" page goes back to the Store rows.
        if screen == .store, storeBrowse != nil {
            closeStoreBrowse()
            return
        }
        if playMenuIndex != nil {
            playMenuIndex = nil
            return
        }
        // B in the media viewer closes it, not the Store page.
        if storeMedia != nil {
            storeMedia = nil
            return
        }
        guard stack.count > 1 else { return }
        stack.removeLast()
    }

    /// One scroll step of the mouse wheel or the trackpad. `forward` shows the
    /// items after the focus (down, or right).
    func scroll(vertical: Bool, forward: Bool) {
        guard account == .ready, installPrompt == nil, friendCard == nil, stream == nil else { return }
        if statusPanel != nil {
            if statusPanel == .notifications, vertical { moveNotifications(forward ? .down : .up) }
            return
        }
        if setup != nil {
            moveSetup(forward ? (vertical ? .down : .right) : (vertical ? .up : .left))
            return
        }
        // These lists scroll natively, so the wheel must not also move the focus.
        switch screen {
        case .library, .achievementHub, .achievements, .friends, .saveBackups, .gameFolders, .gameSettings: return
        case .store where showsStoreResults: return
        default: break
        }
        guard vertical else {
            move(forward ? .right : .left)
            return
        }
        switch screen {
        case .home where homeRow == 0:
            move(forward ? .right : .left)   // The game row is horizontal.
        case .detail, .storeItem:
            break                            // One row of buttons only.
        default:
            move(forward ? .down : .up)
        }
    }

    func home() {
        if stream != nil {
            openStreamMenu()
            return
        }
        installPrompt = nil
        friendCard = nil
        stack = [.home]
    }

    /// X: the library filter, or stop / remove in Downloads.
    func xPressed() {
        guard stream == nil else { return }
        if statusPanel == .notifications {
            clearNotifications()
            return
        }
        // A sign-in failure: A signs in again, X only tries again.
        if accountNeedsSignIn {
            Task { await retry() }
            return
        }
        guard account == .ready, setup == nil, installPrompt == nil, statusPanel == nil else { return }
        switch screen {
        case .library:
            shiftLibraryFilter(1)
        case .downloads:
            if let task = focusedDownload { downloads.stopOrRemove(task.id) }
        case .messages:
            Task { await loadInbox(notify: false) }
        case .friends where friendCard == nil:
            Task { await loadFriends(force: true) }
        case .store where !isTyping && storeBrowse != nil:
            storeBrowseAlphabetical.toggle()
            filterStoreBrowse()
        case .store where !isTyping:
            Task { await loadStore(force: true) }
        case .achievements:
            showSecrets.toggle()
        case .achievementHub:
            Task { await loadHistory(force: true) }
        case .saveBackups(let id):
            requestDelete(gameID: id)
        case .gameFolders:
            removeFocusedGameFolder()
        case .runtimes(nil):
            prepareFocusedRuntime()
        case .settings where focusedSettingsRow == .installFolder:
            showGameFolder(downloads.installRoot)
        default:
            break
        }
    }

    func yPressed() {
        if case .runtimes(nil) = screen, stream == nil, setup == nil, installPrompt == nil, statusPanel == nil {
            updateFocusedRuntime()
        } else {
            focusSearch()
        }
    }

    // MARK: - Mouse

    func tapHome(row: Int, index: Int) {
        homeRow = row
        homeIndex[row] = index
        confirm()
    }

    func tapFilter(_ filter: LibraryFilter) {
        setLibraryFilter(filter)
        libraryFocus = .filters
    }

    func tapHideScoreOne() {
        libraryFocus = .hideScoreOne
        toggleHideScoreOne()
    }

    func tapLibrary(_ index: Int) {
        libraryFocus = .grid
        libraryIndex = index
        confirm()
    }

    func tapDetail(_ index: Int) {
        let menuWasOpen = playMenuIndex != nil
        playMenuIndex = nil
        detailMediaIndex = nil
        // A second click on the arrow closes the menu.
        if menuWasOpen, detailIndex == index { return }
        detailIndex = index
        confirm()
    }

    func tapPlayMenu(_ index: Int) {
        playMenuIndex = index
        confirm()
    }

    func tapDownload(_ index: Int) {
        downloadIndex = index
        confirm()
    }

    /// A click on a row of the current category.
    func tapSettings(_ index: Int) {
        settingsFocus = .rows
        settingsIndex = index
        confirm()
    }

    /// A click on a category: show its rows; the focus stays on the list.
    func tapSettingsCategory(_ index: Int) {
        settingsCategory = index
        settingsIndex = 0
        settingsFocus = .categories
    }

    /// The rows of the selected category.
    var settingsRows: [SettingsRow] { SettingsCategory.allCases[settingsCategory].rows }

    /// The row with the focus, or nil when the focus is on the category list.
    var focusedSettingsRow: SettingsRow? {
        guard settingsFocus == .rows, settingsRows.indices.contains(settingsIndex) else { return nil }
        return settingsRows[settingsIndex]
    }

    /// Settings opens on the first category, with the focus on the list.
    func resetSettings() {
        // The first category shows the offline PC setting: read it one time.
        Task { await loadOfflinePC() }
        settingsCategory = 0
        settingsFocus = .categories
        settingsIndex = 0
    }

    func tapPrompt(_ index: Int) {
        installPrompt?.focus = index
        confirm()
    }

    // MARK: - Navigation

    private func detailAction(_ action: DetailAction, game: Game) {
        switch action {
        case .primary:
            switch game.installState {
            case .notInstalled: requestInstall(game)
            case .downloading: openDownloads(focus: game.id)
            case .installed: playOrStop(game)
            }
        case .achievements:
            openAchievements(game)
        case .saves:
            openSaveBackups(game)
        case .update:
            requestUpdate(game)
        case .playMenu:
            playMenuIndex = Self.playMenuActions.firstIndex(of: .stream)
        case .stream:
            startStream(game)
        case .gameSettings:
            gameSettingsCategory = .runtime
            gameSettingsFocus = .categories
            gameSettingsIndex = 0
            stack.append(.gameSettings(game.id))
        case .compatibility:
            openCompatibility(game)
        case .uninstall:
            requestUninstall(game)
        }
    }

    /// A on Uninstall: ask first. The focus starts on Cancel.
    func requestUninstall(_ game: Game) {
        guard let install = downloads.installs[game.id] else { return }
        if playState.gameID == game.id {
            showToast("Stop \(game.title) first.")
            return
        }
        var prompt = InstallPrompt(game: game)
        prompt.stage = .uninstall(path: install.path, bytes: nil)
        prompt.focus = 1
        installPrompt = prompt
        let path = install.path
        Task.detached {
            let bytes = DownloadManager.folderSize(path)
            await MainActor.run {
                guard let current = self.installPrompt, current.game.id == game.id,
                      case .uninstall(let p, nil) = current.stage else { return }
                self.installPrompt?.stage = .uninstall(path: p, bytes: bytes)
            }
        }
    }

    func uninstallGame(_ game: Game) {
        guard !demo else {
            showToast("Demo mode cannot delete games.")
            return
        }
        guard playState.gameID != game.id, uploadingSaves != game.id else {
            showToast("Stop \(game.title) first.")
            return
        }
        do {
            try downloads.uninstall(game.id)
            detailIndex = 0
            // Game settings is only for an installed game: go back to the game page.
            if screen == .gameSettings(game.id) { stack.removeLast() }
            showToast("\(game.title) is uninstalled. Its saves stay in the cloud and on this Mac.", seconds: 5)
        } catch {
            showToast(error.localizedDescription, seconds: 8)
        }
    }

    /// The menu of the arrow next to Play or Install.
    static let playMenuActions: [DetailAction] = [.primary, .stream]

    /// The buttons of the game page. A cloud game has an arrow next to Play or Install, with
    /// Stream in its menu. Without Play and Install, Stream is a button.
    func detailActions(for game: Game) -> [DetailAction] {
        // A game without a package that iOdus can install, or that is not out yet, has no Install button.
        let noInstall = game.installState == .notInstalled
            && (game.launcher != nil || game.noPackage || storeDetails[game.id]?.upcoming == true)
        var actions: [DetailAction] = noInstall ? [] : [.primary]
        if isCloudGame(game) { actions.append(noInstall ? .stream : .playMenu) }
        if availableUpdate(for: game) != nil { actions.append(.update) }
        actions.append(.achievements)
        if game.installState == .installed { actions.append(.gameSettings) }
        if hasCompatibilityPage(game) { actions.append(.compatibility) }
        // An installed game has its save backups in Game settings > Files.
        if game.installState != .installed, hasSaveBackups(game) { actions.append(.saves) }
        return actions
    }

    func openDetail(_ id: Game.ID) {
        detailIndex = 0
        detailMediaIndex = nil
        storeMedia = nil
        Task { await loadStoreDetails(id) }
        stack.append(.detail(id))
        if let game = game(id) { Task { await resolveCloudEdition(game) } }
        if downloads.installs[id] != nil { Task { await loadInstalledVersions([id]) } }
    }

    private func openLibrary() {
        libraryIndex = 0
        libraryFocus = .grid
        librarySearch = ""
        stack.append(.library)
    }

    func openDownloads(focus id: String? = nil) {
        downloadIndex = id.flatMap { id in downloadTasks.firstIndex { $0.id == id } } ?? 0
        stack.append(.downloads)
    }

    private func moveHome(_ d: Direction) {
        switch d {
        case .up: homeRow = 0
        case .down: homeRow = 1
        case .left: homeIndex[homeRow] = max(0, homeIndex[homeRow] - 1)
        case .right:
            let last = homeRow == 0 ? recent.count : shortcuts.count - 1
            homeIndex[homeRow] = min(last, homeIndex[homeRow] + 1)
        }
    }

    private func moveLibrary(_ d: Direction) {
        switch libraryFocus {
        case .search:
            // The search box is at the top middle, above the grid.
            switch d {
            case .down: libraryFocus = libraryGames.isEmpty ? .filters : .grid
            case .left: libraryFocus = .filters
            default: break
            }
            return
        case .filters:
            let all = LibraryFilter.allCases
            let index = all.firstIndex(of: libraryFilter)!
            switch d {
            case .up: if index > 0 { setLibraryFilter(all[index - 1]) } else { libraryFocus = .search }
            case .down: if index < all.count - 1 { setLibraryFilter(all[index + 1]) } else { libraryFocus = .hideScoreOne }
            case .right: if !libraryGames.isEmpty { libraryFocus = .grid }
            case .left: break
            }
            return
        case .hideScoreOne:
            switch d {
            case .up: libraryFocus = .filters
            case .right: if !libraryGames.isEmpty { libraryFocus = .grid }
            default: break
            }
            return
        case .grid:
            break
        }
        let n = libraryGames.count, c = libraryColumns
        guard n > 0 else {
            libraryFocus = .filters
            return
        }
        // New scores can make the list shorter.
        libraryIndex = min(libraryIndex, n - 1)
        switch d {
        case .left:
            if libraryIndex % c > 0 { libraryIndex -= 1 } else { libraryFocus = .filters }
        case .right: if libraryIndex % c < c - 1, libraryIndex + 1 < n { libraryIndex += 1 }
        case .up: if libraryIndex - c >= 0 { libraryIndex -= c } else { libraryFocus = .search }
        case .down: libraryIndex = min(n - 1, libraryIndex + c)
        }
    }

    private func moveDownloads(_ d: Direction) {
        switch d {
        case .up: downloadIndex = max(0, downloadIndex - 1)
        case .down: downloadIndex = min(max(0, downloadTasks.count - 1), downloadIndex + 1)
        default: break
        }
    }

    /// The rows of a game's settings page: the Easy Anti-Cheat row only for a game that uses it,
    /// the Metal backend and DLSS rows only for a runtime that has them.
    func gameSettingsRows(_ game: Game) -> [GameSettingsRow] {
        let runtime = runtime(for: game)
        return GameSettingsRow.allCases.filter {
            switch $0 {
            case .metalBackend: runtime.hasMetalBackendChoice
            case .dlss: runtime.supportsDLSS
            case .antiCheat: usesEasyAntiCheat(game)
            case .saves: hasSaveBackups(game)
            default: true
            }
        }
    }

    /// The rows of one category that this game shows.
    func gameSettingsRows(_ game: Game, in category: GameSettingsCategory) -> [GameSettingsRow] {
        let shown = gameSettingsRows(game)
        return category.rows.filter(shown.contains)
    }

    /// The focused row of the Game settings page.
    var focusedGameSettingsRow: GameSettingsRow? {
        guard case .gameSettings(let id) = screen, gameSettingsFocus == .rows, let game = game(id) else { return nil }
        let rows = gameSettingsRows(game, in: gameSettingsCategory)
        return rows.indices.contains(gameSettingsIndex) ? rows[gameSettingsIndex] : nil
    }

    private func moveGameSettings(_ d: Direction) {
        guard case .gameSettings(let id) = screen, let game = game(id) else { return }
        switch (gameSettingsFocus, d) {
        case (.categories, .up), (.categories, .down):
            let next = gameSettingsCategory.rawValue + (d == .up ? -1 : 1)
            gameSettingsCategory = GameSettingsCategory(rawValue: next) ?? gameSettingsCategory
            gameSettingsIndex = 0
        case (.categories, .right):
            gameSettingsFocus = .rows
            gameSettingsIndex = 0
        case (.rows, .up): gameSettingsIndex = max(0, gameSettingsIndex - 1)
        case (.rows, .down):
            gameSettingsIndex = min(gameSettingsRows(game, in: gameSettingsCategory).count - 1, gameSettingsIndex + 1)
        case (.rows, .left): gameSettingsFocus = .categories
        default: break
        }
    }

    /// A click on a category: show its rows; the focus stays on the list.
    func tapGameSettingsCategory(_ category: GameSettingsCategory) {
        gameSettingsCategory = category
        gameSettingsIndex = 0
        gameSettingsFocus = .categories
    }

    func tapGameSettings(_ index: Int) {
        gameSettingsFocus = .rows
        gameSettingsIndex = index
        confirm()
    }

    /// A on a row of the Game settings page.
    func chooseGameSetting(_ row: GameSettingsRow, game: Game) {
        var options = gameOptions.options(game.id)
        let running = playState.gameID == game.id
        switch row {
        case .runtime:
            openRuntimes(gameID: game.id)
            return
        case .checkUpdates:
            if availableUpdate(for: game) != nil { requestUpdate(game) } else { checkGameUpdateNow(game) }
            return
        case .showInFinder:
            if let path = downloads.installs[game.id]?.path {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            return
        case .saves:
            openSaveBackups(game)
            return
        case .move:
            requestMove(game)
            return
        case .uninstall:
            requestUninstall(game)
            return
        case .resetDisplay:
            resetDisplaySettings(game)
            return
        case .display:
            guard isUnityGame(game) else {
                showToast("iOdus can choose the display only for Unity games now.", seconds: 5)
                return
            }
            options.display = Displays.next(after: options.display, in: Displays.wineOrder())
            gameOptions.set(game.id, options)
            if running { showToast("The display changes when you start the game again.", seconds: 5) }
        case .metalBackend:
            options.metalBackend = MetalBackend.nextChoice(after: options.metalBackend)
            gameOptions.set(game.id, options)
            if running { showToast("The Metal backend changes when you start the game again.", seconds: 5) }
        case .dlss:
            let recipe = GameCompat.environment(for: game.id)["D3DM_ENABLE_METALFX"]
            let on = !GameOptions.wantsDLSS(options.dlss, recipe: recipe)
            options.dlss = on == GameOptions.wantsDLSS(nil, recipe: recipe) ? nil : on
            gameOptions.set(game.id, options)
            if running { showToast("DLSS changes when you start the game again.", seconds: 5) }
        case .antiCheat:
            options.withoutAntiCheat = options.withoutAntiCheat == true ? nil : true
            gameOptions.set(game.id, options)
            if options.withoutAntiCheat == true { showToast(GameConfig.antiCheatWarning, seconds: 6) }
        case .retina:
            options.retina.toggle()
            gameOptions.set(game.id, options)
            if running { showToast("The resolution changes when you start the game again.", seconds: 5) }
        case .performance:
            let old = overlayMode(for: playState.gameID)
            options.overlay = PerformanceOverlayMode.nextGameChoice(after: options.overlay)
            gameOptions.set(game.id, options)
            overlayChanged(from: old)
        }
        objectWillChange.send()
    }

    /// Removes the screen settings that a Unity game saved in the prefix of its runtime.
    private func resetDisplaySettings(_ game: Game) {
        guard let path = downloads.installs[game.id]?.path,
              let unity = UnityGame.detect(in: URL(fileURLWithPath: path)) else {
            showToast("iOdus can reset the display settings only for Unity games now.", seconds: 5)
            return
        }
        guard playState.gameID != game.id else {
            showToast("Stop \(game.title) first.")
            return
        }
        // One reset at a time: a second press waits for the first one.
        guard resettingDisplay == nil else { return }
        let runtime = runtime(for: game)
        guard FileManager.default.fileExists(atPath: runtime.prefix.path), runtime.problem == nil else {
            showToast("\(game.title) saved no display settings on \(runtime.name) yet.", seconds: 5)
            return
        }
        resettingDisplay = game.id
        showToast("Resetting the display settings of \(game.title)…", seconds: 60)
        Task {
            defer { resettingDisplay = nil }
            do {
                try runtime.linkSignedLoader()
                let count = try await runtime.resetUnityDisplay(unity)
                showToast(count == 0 ? "\(game.title) saved no display settings on \(runtime.name)."
                                     : "The display settings of \(game.title) are reset. It starts on its defaults.", seconds: 6)
            } catch {
                showToast(error.localizedDescription, seconds: 8)
            }
        }
    }

    /// After a change of an overlay choice: the system panel changes now;
    /// the Metal HUD starts with the game, so the running game keeps its FPS state.
    private func overlayChanged(from old: PerformanceOverlayMode) {
        objectWillChange.send()
        let new = overlayMode(for: playState.gameID)
        if isPlaying, old.showsFPS != new.showsFPS {
            showToast("The FPS counter changes when you start the game again.", seconds: 5)
        }
        PerformanceOverlay.shared.update(playing: isPlaying, mode: new)
    }

    private func moveSettings(_ d: Direction) {
        switch (settingsFocus, d) {
        case (.categories, .up), (.categories, .down):
            let next = settingsCategory + (d == .up ? -1 : 1)
            settingsCategory = min(max(0, next), SettingsCategory.allCases.count - 1)
            settingsIndex = 0
        case (.categories, .right):
            settingsFocus = .rows
            settingsIndex = 0
        case (.rows, .up): settingsIndex = max(0, settingsIndex - 1)
        case (.rows, .down): settingsIndex = min(settingsRows.count - 1, settingsIndex + 1)
        case (.rows, .left): settingsFocus = .categories
        default: break
        }
    }

    private func moveDetail(_ d: Direction) {
        let media = storeMediaList(currentDetailID ?? "").count
        if let shown = storeMedia {
            if d == .left { storeMedia = max(0, shown - 1) }
            if d == .right { storeMedia = min(media - 1, shown + 1) }
            return
        }
        if let i = detailMediaIndex {
            switch d {
            case .up: detailMediaIndex = nil
            case .left: detailMediaIndex = max(0, i - 1)
            case .right: detailMediaIndex = min(media - 1, i + 1)
            default: break
            }
            return
        }
        if let i = playMenuIndex {
            if d == .up { playMenuIndex = max(0, i - 1) }
            if d == .down { playMenuIndex = min(Self.playMenuActions.count - 1, i + 1) }
            return
        }
        switch d {
        case .down where media > 0: detailMediaIndex = 0
        case .left: detailIndex = max(0, detailIndex - 1)
        case .right:
            let count = game(currentDetailID ?? "").map { detailActions(for: $0).count } ?? DetailAction.allCases.count
            detailIndex = min(count - 1, detailIndex + 1)
        default: break
        }
    }

    func open(shortcut: Shortcut) {
        switch shortcut.id {
        case "library": openLibrary()
        case "downloads": openDownloads()
        case "settings":
            resetSettings()
            stack.append(.settings)

        case "achievements": openAchievementHub()
        case "social": openSocial()
        case "store": openStore()
        default: showToast("\(shortcut.title) comes later.")
        }
    }
}

enum DetailAction: Int, CaseIterable {
    case primary, achievements, stream
    case playMenu       // The arrow next to Play or Install, only for a cloud game
    case update         // Only for an installed game with a newer Store package
    case gameSettings   // Only for an installed game
    case compatibility  // Only for a game with a recipe or a score, or that the player can report
    case uninstall      // Only for an installed game
    case saves          // Only for a game with save backups that is not installed; always the last button

    func title(for game: Game, play: PlayState = .idle) -> String {
        switch self {
        case .primary:
            if play.gameID == game.id {
                if case .playing = play { return "Stop game" }
                return "Starting…"
            }
            switch game.installState {
            case .installed: return "Play"
            case .notInstalled: return "Install"
            case .downloading: return "View download"
            }
        case .achievements: return "Achievements"
        case .stream: return "Stream"
        case .playMenu: return "More ways to play"
        case .update: return "Update"
        case .gameSettings: return "Game settings"
        case .compatibility: return "Compatibility"
        case .uninstall: return "Uninstall"
        case .saves: return "Save backups"
        }
    }

    func symbol(for game: Game, play: PlayState = .idle) -> String {
        switch self {
        case .primary:
            if play.gameID == game.id {
                if case .playing = play { return "stop.fill" }
                return "hourglass"
            }
            switch game.installState {
            case .installed: return "play.fill"
            case .notInstalled: return "arrow.down.to.line"
            case .downloading: return "arrow.down.circle"
            }
        case .achievements: return "trophy.fill"
        case .stream: return "cloud.fill"
        case .playMenu: return "chevron.down"
        case .update: return "arrow.down.circle.fill"
        case .gameSettings: return "slider.horizontal.3"
        case .compatibility: return "wrench.and.screwdriver"
        case .uninstall: return "trash"
        case .saves: return "clock.arrow.circlepath"
        }
    }
}

enum SettingsRow: Int, CaseIterable {
    case account, installFolder, downloadLimit, rescan, fullScreen, performance, appUpdate, releaseNotes, updates, prereleases, runtime, vcRuntime,
         backend, exportLogs, about, support, offlinePC, askReport, reportAnyGame

    /// False for a row that only shows information.
    var hasAction: Bool { self != .about && self != .backend }
}

/// The state of the in-app update (Settings > Updates).
enum AppUpdateState: Equatable {
    case idle                               // No check yet, or nothing found
    case checking
    case upToDate
    case available(String)                  // The version
    case downloading(String, Double)        // The version, 0...1
    case verifying(String)
    case installing(String)
    case failed(String, String)             // The version, the reason

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }
}

/// The categories of the Settings page. Each one has few rows, so that a
/// category always fits in the window.
enum SettingsCategory: Int, CaseIterable, SettingsTab {
    case account, games, display, runtimes, updates, reports, about

    var title: String {
        switch self {
        case .account: "Account"
        case .games: "Games"
        case .display: "Display"
        case .runtimes: "Runtimes"
        case .updates: "Updates"
        case .reports: "Reports"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .account: "person.crop.circle"
        case .games: "gamecontroller"
        case .display: "display"
        case .runtimes: "cpu"
        case .updates: "arrow.down.circle"
        case .reports: "star.bubble"
        case .about: "info.circle"
        }
    }

    var rows: [SettingsRow] {
        switch self {
        case .account: [.account, .offlinePC]
        case .games: [.installFolder, .downloadLimit, .rescan]
        case .display: [.fullScreen, .performance]
        case .runtimes: [.runtime, .vcRuntime]
        case .updates: [.appUpdate, .releaseNotes, .updates, .prereleases]
        case .reports: [.askReport, .reportAnyGame]
        case .about: [.about, .backend, .exportLogs, .support]
        }
    }
}

/// A category in the list on the left of the Settings and Game settings pages.
protocol SettingsTab: Hashable {
    var title: String { get }
    var symbol: String { get }
}

/// Where the focus is on the Settings and Game settings pages.
enum SettingsFocus: Equatable {
    case categories, rows
}

/// The version and the source of the backend, for the Settings page.
struct BackendInfo: Equatable {
    let version: String
    let source: String?
    let path: String

    /// The app bundle has the lock file in Resources; a dev build of the fork has it in nexus/.
    static func lockFile(for cli: XodusCLI) -> URL {
        let repo = cli.url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return Bundle.main.url(forResource: "backend-source.lock", withExtension: "json")
            ?? repo.appendingPathComponent("nexus/backend-source.lock.json")
    }

    static func read(_ cli: XodusCLI) async -> BackendInfo {
        let result = try? await cli.run(["--version"], timeout: 10)
        let version = result.map { String(decoding: $0.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        // A dev build of the fork has the lock file at <repo>/nexus/backend-source.lock.json.
        var source: String?
        let lockFile = lockFile(for: cli)
        if let data = try? Data(contentsOf: lockFile),
           let lock = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let commit = lock["commit"] as? String, let nexus = lock["version"] as? String {
            let patches = (lock["patches"] as? [Any])?.count ?? 0
            source = "Xodus \(commit.prefix(7)) · Nexus patches \(nexus) (\(patches))"
        }
        return BackendInfo(version: version.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown version", source: source,
                           path: cli.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
    }
}
