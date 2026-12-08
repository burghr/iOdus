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
        XCTAssertEqual(model.reportDraft, GameReportDraft())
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
}
