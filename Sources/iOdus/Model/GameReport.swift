import Foundation

/// The report of a player: how well a game runs with one runtime. This is all that
/// iOdus sends. It has no account data: no gamertag, no XUID, no email address.
struct GameReport: Codable, Equatable {
    var productId: String
    /// A random ID of this iOdus install, so that a new report replaces the old one.
    var installId: String
    var score: Int
    var runtime: String
    var iodusVersion: String
    var recipeVersion: Int?
    var macChip: String?
    var macos: String?
    var notes: String?

    /// The limit of the service, in UTF-16 units.
    static let maxNotes = 1000

    /// The meaning of each score, best first.
    static let scores: [(score: Int, meaning: String)] = [
        (5, "Perfect"), (4, "Minor issues"), (3, "Playable with problems"), (2, "Starts, but not playable"), (1, "Does not start"),
    ]
}

struct GameReportError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// The compatibility service (server/ in the repository).
struct GameReportService {
    var url = URL(string: "https://iodus-compat.burghrbytes.com/reports")!
    var key: String
    var installIDFile = GameRuntime.support.appendingPathComponent("report-id")
    var load: (URLRequest) async throws -> (Data, URLResponse) = { try await URLSession.shared.data(for: $0) }

    /// Nil for a build without a report key: it cannot send reports. A release has the key
    /// in Info.plist (scripts/build-app.sh). For a local server, a `swift build` binary
    /// takes the key and the address from the environment.
    static var standard: GameReportService? {
        if let key = Bundle.main.object(forInfoDictionaryKey: "IOdusReportKey") as? String, !key.isEmpty {
            return GameReportService(key: key)
        }
        let environment = ProcessInfo.processInfo.environment
        guard let key = environment["IODUS_REPORT_KEY"], !key.isEmpty,
              let url = environment["IODUS_REPORT_URL"].flatMap(URL.init(string:)) else { return nil }
        return GameReportService(url: url, key: key)
    }

    /// The random ID of this install. The first report makes it.
    func installID() throws -> String {
        if let text = try? String(contentsOf: installIDFile, encoding: .utf8),
           let id = UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return id.uuidString.lowercased()
        }
        let id = UUID().uuidString.lowercased()
        try FileManager.default.createDirectory(at: installIDFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(id.utf8).write(to: installIDFile, options: .atomic)
        return id
    }

    func send(_ report: GameReport) async throws {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "X-Report-Key")
        request.httpBody = try JSONEncoder().encode(report)
        let (_, response) = try await load(request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 201: return
        case 403: throw GameReportError("This iOdus version cannot send reports. Install the newest version.")
        case 429: throw GameReportError("Too many reports. Try again in one minute.")
        case let status: throw GameReportError("The report was not sent (error \(status ?? 0)). Try again later.")
        }
    }
}

enum GameReportRow: Int, CaseIterable {
    case runtime, score, notes, send
}

/// The state of the report page.
struct GameReportDraft: Equatable {
    var gameID: Game.ID = ""
    var runtimeID = ""
    var score: Int?
    var notes = ""
    var row = GameReportRow.score
    var sending = false
}

/// The rows of the Compatibility page.
enum CompatibilityRow: Hashable {
    case report
    case section(Int)
    case source
}

extension AppModel {
    /// Only for a game that the player started in iOdus, in a build that can send reports.
    func canReport(_ game: Game) -> Bool {
        reportService != nil && playHistory.lastPlayed[game.id] != nil
    }

    func compatibilityRows(for game: Game) -> [CompatibilityRow] {
        (canReport(game) ? [.report] : [])
            + compatibilityReport(for: game).sections.indices.map { .section($0) }
            + (GameCompat.recipe(game.id) == nil ? [] : [.source])
    }

    /// Opens the report page. A report of the same game that was not sent stays.
    func openReport(_ game: Game) {
        guard canReport(game) else { return }
        if reportDraft.gameID != game.id { reportDraft = GameReportDraft(gameID: game.id) }
        if !runtimes.contains(where: { $0.id == reportDraft.runtimeID }) { reportDraft.runtimeID = runtime(for: game).id }
        reportDraft.row = .score
        stack.append(.reportGame(game.id))
    }

    func moveReport(_ direction: Direction) {
        let row = reportDraft.row
        switch direction {
        case .up: reportDraft.row = GameReportRow(rawValue: row.rawValue - 1) ?? row
        case .down: reportDraft.row = GameReportRow(rawValue: row.rawValue + 1) ?? row
        case .left, .right:
            guard !reportDraft.sending else { return }
            let step = direction == .left ? -1 : 1
            if row == .runtime, let index = runtimes.firstIndex(where: { $0.id == reportDraft.runtimeID }) {
                reportDraft.runtimeID = runtimes[min(max(0, index + step), runtimes.count - 1)].id
            }
            if row == .score {
                // The scores show from 5 to 1. The first step selects an end of the list.
                let scores = GameReport.scores.map(\.score)
                let index = reportDraft.score.flatMap(scores.firstIndex(of:))
                reportDraft.score = index.map { scores[min(max(0, $0 + step), scores.count - 1)] }
                    ?? (step > 0 ? scores.first : scores.last)
            }
        }
    }

    func confirmReport(_ game: Game) {
        switch reportDraft.row {
        case .runtime:
            guard !reportDraft.sending, let index = runtimes.firstIndex(where: { $0.id == reportDraft.runtimeID }) else { return }
            reportDraft.runtimeID = runtimes[(index + 1) % runtimes.count].id
        case .score: reportDraft.row = .notes
        case .notes: reportDraft.row = .send
        case .send: Task { await sendReport(game) }
        }
    }

    func typeReportNotes(_ text: String) {
        guard !reportDraft.sending, reportDraft.notes.utf16.count + text.utf16.count <= GameReport.maxNotes else { return }
        reportDraft.notes += text
    }

    /// The facts that iOdus adds to the report, for the report page and the report itself.
    func reportFacts(for game: Game) -> (version: String, recipe: Int?, chip: String?, macOS: String) {
        // The service takes only the numbers: "0.2.0-beta" is "0.2.0".
        let version = UpdateCheck.currentVersion ?? "0.0.0"
        let macOS = ProcessInfo.processInfo.operatingSystemVersion
        return (String(version.prefix { $0.isNumber || $0 == "." }),
                GameCompat.recipe(game.id) == nil ? nil : GameRecipes.current.version,
                LogExport.sysctl("machdep.cpu.brand_string"),
                "\(macOS.majorVersion).\(macOS.minorVersion).\(macOS.patchVersion)")
    }

    func sendReport(_ game: Game) async {
        guard let service = reportService, !reportDraft.sending else { return }
        guard let score = reportDraft.score else {
            reportDraft.row = .score
            showToast("Select a score first.")
            return
        }
        reportDraft.sending = true
        do {
            let facts = reportFacts(for: game)
            let notes = reportDraft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            try await service.send(GameReport(
                productId: game.id, installId: service.installID(), score: score, runtime: reportDraft.runtimeID,
                iodusVersion: facts.version, recipeVersion: facts.recipe, macChip: facts.chip, macos: facts.macOS,
                notes: notes.isEmpty ? nil : notes))
            // The player can be on another page now.
            if reportDraft.gameID == game.id { reportDraft = GameReportDraft() }
            if screen == .reportGame(game.id) { stack.removeLast() }
            showToast("Thank you. Your report for \(game.title) is sent.", seconds: 5)
        } catch {
            if reportDraft.gameID == game.id { reportDraft.sending = false }
            showToast(error.localizedDescription, seconds: 8)
        }
    }
}
