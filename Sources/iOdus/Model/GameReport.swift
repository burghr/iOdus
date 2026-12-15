import CryptoKit
import Foundation
import IOKit

/// The report of a player: how well a game runs with one runtime. This is all that
/// iOdus sends. It has no account data: no gamertag, no XUID, no email address.
struct GameReport: Codable, Equatable {
    var productId: String
    /// An ID of this Mac (`GameReportService.installID`), so that a new report replaces the old one.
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
    var hardwareID: () -> String? = Self.platformUUID
    /// The ID of a Mac that gives no hardware ID.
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

    /// The hardware UUID of this Mac. It stays the same after a new install of iOdus or macOS.
    static func platformUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }

    /// One ID for each Mac: a hash of the hardware UUID, in the form of a UUID. The hardware
    /// UUID itself does not leave the Mac, and the hash is only for the reports of iOdus.
    /// Without a hardware UUID, the first report makes a random ID.
    func installID() throws -> String {
        if let hardware = hardwareID(), !hardware.isEmpty {
            let b = Array(SHA256.hash(data: Data("iodus-report:\(hardware.lowercased())".utf8)))
            return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                               b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])).uuidString.lowercased()
        }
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

/// The report switches of Settings > Reports, and the reports that this Mac sent or declined.
struct GameReportSettings {
    enum List: String {
        case sent = "reportsSent"
        case declined = "reportsDeclined"
    }

    let defaults: UserDefaults

    /// Ask for a report after a game. The default is on.
    var ask: Bool {
        get { defaults.object(forKey: "askForReport") as? Bool ?? true }
        nonmutating set { defaults.set(newValue, forKey: "askForReport") }
    }

    /// Also report games that the player did not start in iOdus. The default is off.
    var anyGame: Bool {
        get { defaults.bool(forKey: "reportAnyGame") }
        nonmutating set { defaults.set(newValue, forKey: "reportAnyGame") }
    }

    /// The scores that this Mac sent ("game/runtime": score), until the service shows a
    /// score for that game and runtime. The scores show at once (AppModel.showScores).
    var localScores: [String: Int] {
        defaults.dictionary(forKey: "reportScoresLocal") as? [String: Int] ?? [:]
    }

    func setLocalScore(game: Game.ID, runtime: String, score: Int) {
        var scores = localScores
        scores["\(game)/\(runtime)"] = score
        defaults.set(scores, forKey: "reportScoresLocal")
    }

    func removeLocalScores(_ keys: [String]) {
        guard !keys.isEmpty else { return }
        var scores = localScores
        for key in keys { scores[key] = nil }
        defaults.set(scores, forKey: "reportScoresLocal")
    }

    func contains(game: Game.ID, runtime: String, in list: List) -> Bool {
        defaults.stringArray(forKey: list.rawValue)?.contains("\(game)/\(runtime)") ?? false
    }

    func add(game: Game.ID, runtime: String, to list: List) {
        guard !contains(game: game, runtime: runtime, in: list) else { return }
        defaults.set((defaults.stringArray(forKey: list.rawValue) ?? []) + ["\(game)/\(runtime)"], forKey: list.rawValue)
    }
}

enum GameReportRow: Int, CaseIterable {
    case runtime, score, notes, send
}

/// The state of the report page.
struct GameReportDraft: Equatable {
    /// The answer of the service changes only the draft that was sent.
    let id = UUID()
    var gameID: Game.ID = ""
    var runtimeID = ""
    var score: Int?
    var notes = ""
    var row = GameReportRow.score
    var sending = false
}

extension AppModel {
    /// Only for a game that the player started in iOdus (or any game, with the switch in
    /// Settings > Reports), in a build that can send reports.
    func canReport(_ game: Game) -> Bool {
        reportService != nil && (reportSettings.anyGame || playHistory.lastPlayed[game.id] != nil)
    }

    /// After a game: asks for a report, unless the player reported this game with this
    /// runtime or does not want the question. A crash counts too; a start that failed
    /// before the game ran does not.
    func askForReport(gameID: Game.ID, ran: Bool) {
        guard let runtimeID = playRuntime.removeValue(forKey: gameID), ran, reportSettings.ask,
              let game = game(gameID), canReport(game), runtimes.contains(where: { $0.id == runtimeID }),
              !reportSettings.contains(game: gameID, runtime: runtimeID, in: .sent),
              !reportSettings.contains(game: gameID, runtime: runtimeID, in: .declined),
              installPrompt == nil, setup == nil, stream == nil, !isTyping, screen != .reportGame(gameID) else { return }
        var prompt = InstallPrompt(game: game)
        prompt.stage = .askReport(runtimeID: runtimeID)
        installPrompt = prompt
    }

    /// Opens the report page. A report of the same game that was not sent stays.
    /// `runtimeID` is the runtime of the game that just ended; nil: the one the game uses now.
    func openReport(_ game: Game, runtimeID: String? = nil) {
        guard canReport(game) else { return }
        if reportDraft.gameID != game.id || (runtimeID != nil && runtimeID != reportDraft.runtimeID) {
            reportDraft = GameReportDraft(gameID: game.id, runtimeID: runtimeID ?? "")
        }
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
        let draftID = reportDraft.id
        let runtimeID = reportDraft.runtimeID
        do {
            let facts = reportFacts(for: game)
            let notes = reportDraft.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            try await service.send(GameReport(
                productId: game.id, installId: service.installID(), score: score, runtime: runtimeID,
                iodusVersion: facts.version, recipeVersion: facts.recipe, macChip: facts.chip, macos: facts.macOS,
                notes: notes.isEmpty ? nil : notes))
            reportSettings.add(game: game.id, runtime: runtimeID, to: .sent)
            reportSettings.setLocalScore(game: game.id, runtime: runtimeID, score: score)
            showScores(serviceScores)
            // The player can be on another page now, or can write a new report.
            if reportDraft.id == draftID {
                reportDraft = GameReportDraft()
                if screen == .reportGame(game.id) { stack.removeLast() }
            }
            showToast("Thank you. Your report for \(game.title) is sent. Your score shows now. The scores of all players change within one hour.", seconds: 6)
        } catch {
            if reportDraft.id == draftID { reportDraft.sending = false }
            showToast(error.localizedDescription, seconds: 8)
        }
    }
}
