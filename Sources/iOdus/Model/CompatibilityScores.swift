import Foundation

/// The scores that players gave each game, by product ID and runtime ID. The service
/// (server/ in the repository) makes the file from the reports every 30 minutes.
struct CompatibilityScores: Equatable {
    struct Score: Equatable, Decodable {
        var score: Double       // The median, 1 to 5
        var count: Int
        var reason: String?     // Not from a report: why iOdus cannot run the game

        /// A score between two steps has the meaning of the lower one.
        var meaning: String { GameReport.scores.first { Double($0.score) <= score }?.meaning ?? "" }

        /// The score as text, with at most one decimal.
        var number: String { score.formatted(.number.precision(.fractionLength(0...1))) }

        var reports: String { count == 1 ? "1 report" : "\(count) reports" }

        /// The hover hint of the badge on a tile.
        var hint: String {
            if let reason { return "Does not run on a Mac\n\(reason)" }
            return "Mac compatibility: \(number) of 5, \(meaning)\nFrom \(count == 1 ? "1 player report" : "\(count) player reports") for the best runtime"
        }
    }

    private struct File: Decodable {
        struct Entry: Decodable { var runtimes: [String: Score] }
        var schema: Int
        var games: [String: Entry]
    }

    static let schema = 1
    static let url = URL(string: "https://iodus-compat.burghrbytes.com/summary.json")!
    /// Always asks the service: the response allows a copy for 30 minutes, which would hide new scores.
    static var request: URLRequest { URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData) }
    static var cachedURL: URL { GameRuntime.support.appendingPathComponent("compat-scores.json") }

    var games: [String: [String: Score]] = [:]

    subscript(id: Game.ID) -> [String: Score] { games[id.uppercased()] ?? [:] }

    /// The scores with the reports of this Mac ("game/runtime": score) that the service does
    /// not show yet. A score from the service always wins.
    func merging(local: [String: Int]) -> CompatibilityScores {
        var result = self
        for (key, score) in local where (1...5).contains(score) {
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let id = parts[0].uppercased()
            if result.games[id]?[parts[1]] == nil {
                result.games[id, default: [:]][parts[1]] = Score(score: Double(score), count: 1)
            }
        }
        return result
    }

    /// The local scores that the service now has a score for: they can go.
    func covered(_ local: [String: Int]) -> [String] {
        local.keys.filter { key in
            let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
            return parts.count == 2 && games[parts[0].uppercased()]?[parts[1]] != nil
        }
    }

    /// Nil for a file this app cannot use (bad JSON or a newer schema).
    static func parse(_ data: Data) -> CompatibilityScores? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.schema <= schema else { return nil }
        var result = CompatibilityScores()
        for (id, entry) in file.games {
            result.games[id.uppercased()] = entry.runtimes.filter { (1...5).contains($0.value.score) && $0.value.count > 0 }
        }
        return result
    }
}

/// One runtime on the Compatibility page. `score` is nil when nobody sent a report.
struct RuntimeScore: Equatable {
    var id: String
    var name: String
    var score: CompatibilityScores.Score?
    var inUse: Bool
}

/// What the player must do before the game runs well.
enum CompatibilityTask: Hashable {
    case downloadRuntime(id: String, name: String)
    case chooseRuntime(id: String, name: String)
    case antiCheat
}

/// The rows of the Compatibility page that can have the focus.
enum CompatibilityRow: Hashable {
    case task(CompatibilityTask)
    case report
    case changes(Int)       // Opens the page with the changes of iOdus; their number
}

extension AppModel {
    /// The stored scores first, then the newest ones. Without internet, the scores stay as
    /// they are. URLSession keeps the answer for 30 minutes (Cache-Control of the service).
    func refreshCompatibilityScores() async {
        guard !demo else { return }
        if serviceScores.games.isEmpty, let data = try? Data(contentsOf: CompatibilityScores.cachedURL),
           let stored = CompatibilityScores.parse(data) {
            showScores(stored)
        }
        guard let (data, response) = try? await URLSession.shared.data(for: CompatibilityScores.request),
              (response as? HTTPURLResponse)?.statusCode == 200, let fetched = CompatibilityScores.parse(data) else { return }
        try? FileManager.default.createDirectory(at: GameRuntime.support, withIntermediateDirectories: true)
        try? data.write(to: CompatibilityScores.cachedURL, options: .atomic)
        // The service has the report of this Mac now: its own score is no longer needed.
        reportSettings.removeLocalScores(fetched.covered(reportSettings.localScores))
        showScores(fetched)
    }

    /// The scores of the service, with the scores that this Mac sent and the service does not show yet.
    func showScores(_ scores: CompatibilityScores) {
        serviceScores = scores
        let shown = scores.merging(local: reportSettings.localScores)
        if compatibilityScores != shown { compatibilityScores = shown }
    }

    /// The name of a runtime that is installed or that iOdus offers, else nil.
    private func runtimeName(_ id: String) -> String? {
        runtimes.first { $0.id == id }?.name ?? RuntimeDownload.catalog.first { $0.id == id }?.name
    }

    /// The runtimes with a score, best first, and the runtime that the game uses now.
    /// A report can name any runtime, so an unknown one does not show.
    func runtimeScores(for game: Game) -> [RuntimeScore] {
        let scores = compatibilityScores[game.id]
        let current = runtime(for: game).id
        return Set(scores.keys).union([current]).compactMap { id in
            runtimeName(id).map { RuntimeScore(id: id, name: $0, score: scores[id], inUse: id == current) }
        }
        .sorted {
            let (a, b) = ($0.score, $1.score)
            if a?.score != b?.score { return (a?.score ?? 0) > (b?.score ?? 0) }
            if a?.count != b?.count { return (a?.count ?? 0) > (b?.count ?? 0) }
            return $0.name < $1.name
        }
    }

    /// The score of the best runtime that iOdus knows, for the game page and the tiles.
    /// Nil without reports.
    func bestScore(for id: Game.ID) -> CompatibilityScores.Score? {
        compatibilityScores[id].filter { runtimeName($0.key) != nil }.values
            .max { ($0.score, $0.count) < ($1.score, $1.count) }
    }

    /// The score for a tile. A game that needs a known publisher launcher, or that iOdus can
    /// neither install nor stream, has a 1 until players report it. iOdus makes this 1
    /// itself; it is not a report.
    func tileScore(for game: Game) -> CompatibilityScores.Score? {
        if let score = bestScore(for: game.id) { return score }
        if game.noPackage, let launcher = game.launcher, Catalog.launchers.values.contains(launcher) {
            return .init(score: 1, count: 0, reason: "This game needs \(launcher), which iOdus cannot run")
        }
        guard isUnplayable(game) else { return nil }
        return .init(score: 1, count: 0, reason: "The Store has no PC package that iOdus can install")
    }

    /// The score of a row of the Runtimes page. "Use the default" has the score of the default runtime.
    func runtimeScore(_ row: RuntimeRow, for gameID: Game.ID) -> CompatibilityScores.Score? {
        let id = switch row {
        case .useDefault: defaultRuntime(for: gameID).id
        case .installed(let runtime): runtime.id
        case .available(let download): download.id
        }
        return compatibilityScores[gameID][id]
    }

    /// The best score of the rows of one technology, for its tab on the Runtimes page.
    func bestScore(for gameID: Game.ID, family: RuntimeFamily) -> CompatibilityScores.Score? {
        runtimeRows(for: gameID, family: family).filter { $0.family != nil }
            .compactMap { runtimeScore($0, for: gameID) }
            .max { ($0.score, $0.count) < ($1.score, $1.count) }
    }

    func compatibilityTasks(for game: Game) -> [CompatibilityTask] {
        var tasks: [CompatibilityTask] = []
        // A runtime that this macOS cannot run has no name here: the game page tells the player.
        if let id = GameCompat.requiredRuntime(for: game.id), runtime(for: game).id != id, let name = runtimeName(id) {
            tasks.append(runtimes.contains { $0.id == id } ? .chooseRuntime(id: id, name: name) : .downloadRuntime(id: id, name: name))
        }
        if usesEasyAntiCheat(game), gameOptions.options(game.id).withoutAntiCheat != true { tasks.append(.antiCheat) }
        return tasks
    }

    func compatibilityRows(for game: Game) -> [CompatibilityRow] {
        let changes = compatibilityReport(for: game).changeCount
        return compatibilityTasks(for: game).map { .task($0) }
            + (canReport(game) ? [.report] : [])
            + (changes > 0 || GameCompat.recipe(game.id) != nil ? [.changes(changes)] : [])
    }

    /// The row with the focus. A finished task leaves the list, so the index can be too high.
    func focusedCompatibilityRow(for game: Game) -> CompatibilityRow? {
        let rows = compatibilityRows(for: game)
        return rows.isEmpty ? nil : rows[min(compatibilityIndex, rows.count - 1)]
    }

    /// The Compatibility button of the game page: only when the page has something to show.
    func hasCompatibilityPage(_ game: Game) -> Bool {
        GameCompat.recipe(game.id) != nil || canReport(game) || !compatibilityScores[game.id].isEmpty
    }

    func openCompatibility(_ game: Game) {
        compatibilityIndex = 0
        stack.append(.compatibility(game.id))
        Task { await refreshCompatibilityScores() }
    }

    func moveCompatibility(_ direction: Direction, game: Game) {
        let last = max(0, compatibilityRows(for: game).count - 1)
        switch direction {
        case .up: compatibilityIndex = max(0, min(last, compatibilityIndex) - 1)
        case .down: compatibilityIndex = min(last, compatibilityIndex + 1)
        default: break
        }
    }

    func confirmCompatibility(_ game: Game) {
        switch focusedCompatibilityRow(for: game) {
        case .task(.downloadRuntime(let id, _)), .task(.chooseRuntime(let id, _)):
            openRuntimes(gameID: game.id)
            // The page opens on the runtime in use: go to the one that the game needs.
            for family in RuntimeFamily.allCases {
                let index = runtimeRows(for: game.id, family: family).firstIndex {
                    switch $0 {
                    case .installed(let runtime): runtime.id == id
                    case .available(let download): download.id == id
                    default: false
                    }
                }
                if let index { (runtimeFamily, runtimeIndex) = (family, index) }
            }
        case .task(.antiCheat):
            gameSettingsCategory = .runtime
            gameSettingsFocus = .rows
            gameSettingsIndex = gameSettingsRows(game, in: .runtime).firstIndex(of: .antiCheat) ?? 0
            stack.append(.gameSettings(game.id))
        case .report: openReport(game)
        case .changes:
            changesIndex = 0
            stack.append(.compatibilityChanges(game.id))
        case nil: break
        }
    }
}
