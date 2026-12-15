import XCTest
@testable import iOdus

/// No test sends a report: each one replaces the request.
@MainActor
final class GameReportTests: XCTestCase {
    private var folder: URL!
    private var requests: [URLRequest] = []
    private var status = 201

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-report-\(UUID().uuidString)")
        requests = []
        status = 201
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func model(played: Bool = true) -> (AppModel, Game) {
        let model = AppModel()
        model.startDemo()
        model.playHistory = PlayHistory(file: folder.appendingPathComponent("played.json"))
        let game = model.games[0]
        if played { model.playHistory.record(game.id) }
        model.reportService = GameReportService(
            url: URL(string: "https://test.invalid/reports")!, key: "test-key",
            hardwareID: { nil },
            installIDFile: folder.appendingPathComponent("support/report-id"),
            load: { @MainActor request in
                self.requests.append(request)
                return (Data(), HTTPURLResponse(url: request.url!, statusCode: self.status, httpVersion: nil, headerFields: nil)!)
            })
        model.stack = [.home, .detail(game.id), .compatibility(game.id)]
        return (model, game)
    }

    func testOnlyAPlayedGameInABuildWithAKeyCanBeReported() {
        let (model, game) = model(played: false)
        XCTAssertFalse(model.compatibilityRows(for: game).contains(.report))
        model.playHistory.record(game.id)
        XCTAssertTrue(model.compatibilityRows(for: game).contains(.report))
        XCTAssertTrue(model.detailActions(for: game).contains(.compatibility))
        model.reportService = nil
        XCTAssertFalse(model.compatibilityRows(for: game).contains(.report))
    }

    func testTheReportHasTheChoicesAndNoAccountData() async throws {
        let (model, game) = model()
        model.confirm()                                     // The report row
        XCTAssertEqual(model.screen, .reportGame(game.id))
        model.move(.right); model.move(.right)              // 5, then 4
        XCTAssertEqual(model.reportDraft.score, 4)
        model.move(.down)
        XCTAssertTrue(model.isTyping)
        model.type("Good"); model.type(" "); model.type("x"); model.deleteKey()
        await model.sendReport(game)

        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Report-Key"), "test-key")
        let body = try XCTUnwrap(request.httpBody)
        let report = try JSONDecoder().decode(GameReport.self, from: body)
        XCTAssertEqual(report.productId, game.id)
        XCTAssertEqual(report.score, 4)
        XCTAssertEqual(report.runtime, model.runtime(for: game).id)
        XCTAssertEqual(report.notes, "Good")
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertFalse(text.contains(model.gamertag))
        XCTAssertFalse(text.contains(model.accountName))
        XCTAssertEqual(model.screen, .compatibility(game.id), "The page closes after the report")
        XCTAssertEqual([model.reportDraft.gameID, model.reportDraft.notes], ["", ""])
        XCTAssertNil(model.reportDraft.score)
    }

    func testTheSwitchAllowsAReportOfAnyGame() {
        let (model, game) = model(played: false)
        model.stack = [.home, .settings]
        model.tapSettingsCategory(SettingsCategory.reports.rawValue)
        model.tapSettings(1)
        XCTAssertTrue(model.reportSettings.anyGame)
        XCTAssertTrue(model.canReport(game))
        XCTAssertTrue(model.detailActions(for: game).contains(.compatibility))
        model.tapSettings(1)
        XCTAssertFalse(model.canReport(game))
    }

    /// The game ends: `ran` is false when the start failed before the game ran.
    private func end(_ model: AppModel, _ game: Game, ran: Bool = true) -> Bool {
        model.installPrompt = nil
        model.playRuntime[game.id] = model.runtimes[0].id
        model.askForReport(gameID: game.id, ran: ran)
        return model.installPrompt?.stage == .askReport(runtimeID: model.runtimes[0].id)
    }

    func testTheQuestionAfterAGame() async {
        let (model, game) = model()
        XCTAssertFalse(end(model, game, ran: false), "The game did not run")
        XCTAssertTrue(end(model, game))
        model.tapPrompt(1)
        XCTAssertTrue(end(model, game), "Not now: iOdus asks after the next game")

        model.reportSettings.ask = false
        XCTAssertFalse(end(model, game), "The switch is off")
        model.reportSettings.ask = true

        XCTAssertTrue(end(model, game))
        model.tapPrompt(0)
        XCTAssertEqual(model.screen, .reportGame(game.id))
        XCTAssertEqual(model.reportDraft.runtimeID, model.runtimes[0].id)
        model.reportDraft.score = 5
        await model.sendReport(game)
        XCTAssertEqual(requests.count, 1)
        XCTAssertFalse(end(model, game), "This runtime has a report")
        XCTAssertFalse(model.reportSettings.contains(game: game.id, runtime: "other", in: .sent), "Another runtime has none")
    }

    func testDoNotAskAgainIsForOneGame() {
        let (model, game) = model()
        let other = model.games[1]
        model.playHistory.record(other.id)
        XCTAssertTrue(end(model, game))
        model.tapPrompt(2)
        XCTAssertFalse(end(model, game))
        XCTAssertTrue(end(model, other))
    }

    func testAnOpenDialogStays() {
        let (model, game) = model()
        model.installPrompt = InstallPrompt(game: model.games[1])
        model.playRuntime[game.id] = model.runtimes[0].id
        model.askForReport(gameID: game.id, ran: true)
        XCTAssertEqual(model.installPrompt?.game.id, model.games[1].id)
    }

    func testAScoreIsNecessary() async {
        let (model, game) = model()
        model.openReport(game)
        model.reportDraft.row = .send
        await model.sendReport(game)
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(model.reportDraft.row, .score)
    }

    func testAFailedReportStaysAndCanBeSentAgain() async {
        let (model, game) = model()
        model.openReport(game)
        model.reportDraft.score = 2
        model.reportDraft.notes = "Black screen"
        status = 429
        await model.sendReport(game)
        XCTAssertEqual(model.screen, .reportGame(game.id))
        XCTAssertEqual(model.reportDraft.notes, "Black screen")
        XCTAssertFalse(model.reportDraft.sending)
        model.reportDraft.row = .notes
        model.back()
        XCTAssertEqual(model.screen, .compatibility(game.id))
        model.openReport(game)
        XCTAssertEqual(model.reportDraft.score, 2, "Back keeps the draft")
        status = 201
        await model.sendReport(game)
        XCTAssertEqual(requests.count, 2)
    }

    /// Sends a report, and writes a new one for the same game before the answer comes.
    private func answerAfterANewDraft(status: Int) async -> (AppModel, Game) {
        let (model, game) = model()
        let other = model.games[1]
        model.playHistory.record(other.id)
        var answers: [CheckedContinuation<Void, Never>] = []
        model.reportService?.load = { @MainActor request in
            await withCheckedContinuation { answers.append($0) }
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        model.openReport(game)
        model.reportDraft.score = 5
        let first = Task { await model.sendReport(game) }
        while answers.isEmpty { await Task.yield() }
        model.back(); model.openReport(other); model.back(); model.openReport(game)
        model.reportDraft.score = 2
        model.reportDraft.notes = "New"
        let second = Task { await model.sendReport(game) }
        while answers.count < 2 { await Task.yield() }
        answers[0].resume()
        await first.value
        XCTAssertEqual(model.reportDraft.notes, "New")
        XCTAssertEqual(model.reportDraft.score, 2)
        XCTAssertTrue(model.reportDraft.sending, "The new report still waits for its answer")
        XCTAssertEqual(model.screen, .reportGame(game.id))
        answers[1].resume()
        await second.value
        return (model, game)
    }

    func testAnAnswerDoesNotChangeANewerDraft() async {
        let (sent, game) = await answerAfterANewDraft(status: 201)
        XCTAssertNil(sent.reportDraft.score)
        XCTAssertNotEqual(sent.screen, .reportGame(game.id))
        let (failed, _) = await answerAfterANewDraft(status: 500)
        XCTAssertEqual(failed.reportDraft.notes, "New")
        XCTAssertFalse(failed.reportDraft.sending)
    }

    func testTheIDComesFromTheHardwareButDoesNotShowIt() throws {
        let hardware = "01234567-89AB-CDEF-0123-456789ABCDEF"
        func id(_ hardware: String, _ file: String) throws -> String {
            try GameReportService(key: "", hardwareID: { hardware }, installIDFile: folder.appendingPathComponent(file)).installID()
        }
        let first = try id(hardware, "a")
        XCTAssertEqual(try id(hardware.lowercased(), "b"), first, "A new install has the same ID")
        XCTAssertNotEqual(try id("11234567-89AB-CDEF-0123-456789ABCDEF", "a"), first)
        XCTAssertNotEqual(first, hardware.lowercased())
        XCTAssertNotNil(UUID(uuidString: first), "The service accepts only this form")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("a").path))
        XCTAssertNotNil(GameReportService.platformUUID().flatMap(UUID.init(uuidString:)), "This Mac has a hardware UUID")
    }

    func testTheInstallIDStaysTheSame() throws {
        let service = try XCTUnwrap(model().0.reportService)
        let id = try service.installID()
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(try service.installID(), id)
    }

    func testTheNotesHaveTheLimitOfTheService() {
        let (model, game) = model()
        model.openReport(game)
        model.reportDraft.row = .notes
        model.type(String(repeating: "x", count: GameReport.maxNotes - 1))
        model.type("🎮")                                    // Two UTF-16 units
        XCTAssertEqual(model.reportDraft.notes.utf16.count, GameReport.maxNotes - 1)
    }

    private func serviceScores(_ game: Game, _ runtimes: String) throws -> CompatibilityScores {
        try XCTUnwrap(CompatibilityScores.parse(Data("""
        {"schema":1,"games":{"\(game.id.lowercased())":{"runtimes":{\(runtimes)}}}}
        """.utf8)))
    }

    func testASentScoreShowsAtOnceWhenTheServiceHasNone() async {
        let (model, game) = model()
        let runtime = model.runtime(for: game).id
        XCTAssertNil(model.compatibilityScores[game.id][runtime])
        model.confirm()
        model.move(.right); model.move(.right)              // 4
        await model.sendReport(game)
        XCTAssertEqual(model.compatibilityScores[game.id][runtime], .init(score: 4, count: 1))
        XCTAssertEqual(model.bestScore(for: game.id)?.score, 4)
    }

    func testAScoreOfTheServiceWinsAndReplacesTheLocalOne() async throws {
        let (model, game) = model()
        let runtime = model.runtime(for: game).id
        model.showScores(try serviceScores(game, #""\#(runtime)":{"score":2,"count":3}"#))
        model.confirm()
        model.move(.right)                                  // 5
        await model.sendReport(game)
        XCTAssertEqual(model.compatibilityScores[game.id][runtime]?.score, 2, "The service has a score")

        // A runtime without a score of the service shows the local score.
        model.reportSettings.setLocalScore(game: game.id, runtime: "other", score: 3)
        model.showScores(model.serviceScores)
        XCTAssertEqual(model.compatibilityScores[game.id]["other"]?.score, 3)

        // The service has a score for both now: the local scores can go.
        let fetched = try serviceScores(game, #""\#(runtime)":{"score":4,"count":4},"other":{"score":1,"count":1}"#)
        model.reportSettings.removeLocalScores(fetched.covered(model.reportSettings.localScores))
        XCTAssertEqual(model.reportSettings.localScores, [:])
        model.showScores(fetched)
        XCTAssertEqual(model.compatibilityScores[game.id]["other"]?.score, 1)
    }
}
