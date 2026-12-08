import XCTest
@testable import iOdus

@MainActor
final class CompatibilityPageTests: XCTestCase {
    private var recipes = GameRecipes()

    override func setUp() async throws { recipes = GameRecipes.current }
    override func tearDown() async throws { GameRecipes.current = recipes }

    private func model() -> (AppModel, Game) {
        let model = AppModel()
        model.startDemo()
        model.playHistory = PlayHistory(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json"))
        return (model, model.games[0])
    }

    private func scores(_ game: Game, _ runtimes: String) throws -> CompatibilityScores {
        try XCTUnwrap(CompatibilityScores.parse(Data("""
        {"schema":1,"generatedAt":"2026-12-08T15:00:07.182Z","games":{"\(game.id.lowercased())":{"runtimes":{\(runtimes)}}}}
        """.utf8)))
    }

    func testTheFileOfTheService() throws {
        let (_, game) = model()
        let parsed = try scores(game, """
        "a":{"score":4.5,"count":2,"newestVersion":"0.1.20"},"b":{"score":9,"count":1,"newestVersion":"0.1.20"}
        """)
        XCTAssertEqual(parsed[game.id], ["a": .init(score: 4.5, count: 2)], "A score above 5 is dropped")
        XCTAssertEqual(parsed[game.id]["a"]?.meaning, "Minor issues")
        XCTAssertNil(CompatibilityScores.parse(Data(#"{"schema":2,"games":{}}"#.utf8)), "A newer schema")
        XCTAssertNil(CompatibilityScores.parse(Data("<html>".utf8)))
    }

    func testTheScoresDoNotComeFromTheURLCache() {
        XCTAssertEqual(CompatibilityScores.request.cachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testALauncherGameHasAOneUntilPlayersReportIt() throws {
        let (model, demo) = model()
        var game = demo
        model.cloudProducts = []
        XCTAssertNil(model.tileScore(for: game))
        game.noPackage = true
        game.launcher = "the launcher of the publisher"
        XCTAssertNil(model.tileScore(for: game), "Not a known launcher")
        game.launcher = "the EA app"
        XCTAssertEqual(model.tileScore(for: game)?.number, "1")
        XCTAssertEqual(model.tileScore(for: game)?.hint, "Does not run on a Mac\nThis game needs the EA app, which iOdus cannot run")
        XCTAssertNil(model.bestScore(for: game.id), "It is not a report")
        model.compatibilityScores = try scores(game, #""\#(model.runtimes[0].id)":{"score":4,"count":1}"#)
        XCTAssertEqual(model.tileScore(for: game)?.number, "4")
    }

    func testAGameWithoutAPackageHasAOneWhenItCannotStream() throws {
        let (model, demo) = model()
        var game = Game(id: demo.id, title: demo.title, publisher: "")
        model.cloudProducts = ["9OTHERGAME01"]
        XCTAssertNil(model.tileScore(for: game))
        game.noPackage = true
        XCTAssertEqual(model.tileScore(for: game)?.number, "1")
        XCTAssertEqual(model.tileScore(for: game)?.hint, "Does not run on a Mac\nThe Store has no PC package that iOdus can install")
        model.cloudProducts.insert(game.id)
        XCTAssertNil(model.tileScore(for: game), "It can stream")
        model.cloudProducts = []
        XCTAssertNil(model.tileScore(for: game), "The cloud list is not known")
        model.cloudProducts = ["9OTHERGAME01"]
        model.compatibilityScores = try scores(game, #""\#(model.runtimes[0].id)":{"score":4,"count":1}"#)
        XCTAssertEqual(model.tileScore(for: game)?.number, "4")
    }

    func testTheHoverHint() {
        XCTAssertEqual(CompatibilityScores.Score(score: 4, count: 1).hint,
                       "Mac compatibility: 4 of 5, Minor issues\nFrom 1 player report for the best runtime")
        XCTAssertTrue(CompatibilityScores.Score(score: 5, count: 3).hint.contains("5 of 5, Perfect\nFrom 3 player reports"))
    }

    func testTheStars() {
        XCTAssertEqual(StarsView.symbols(4), ["star.fill", "star.fill", "star.fill", "star.fill", "star"])
        XCTAssertEqual(StarsView.symbols(1.5), ["star.fill", "star.leadinghalf.filled", "star", "star", "star"])
        XCTAssertEqual(Set(StarsView.symbols(5)), ["star.fill"])
        XCTAssertEqual(Set(StarsView.symbols(nil)), ["star"])
        XCTAssertEqual(Set([1.0, 2, 3, 4, 5].map { StarsView.color($0) }).count, 5, "Each step has its color")
        XCTAssertEqual(StarsView.color(4.5), StarsView.color(4))
    }

    func testTheBestRuntimeIsFirstAndAnUnknownOneDoesNotShow() throws {
        let (model, game) = model()
        let current = model.runtime(for: game).id
        XCTAssertEqual(model.runtimeScores(for: game).map(\.id), [current], "The runtime in use shows without a report")
        XCTAssertNil(model.runtimeScores(for: game)[0].score)
        XCTAssertNil(model.bestScore(for: game.id))

        let other = try XCTUnwrap(RuntimeDownload.catalog.first { $0.id != current })
        model.compatibilityScores = try scores(game, """
        "\(current)":{"score":2,"count":9},"\(other.id)":{"score":4,"count":1},"not-a-runtime":{"score":5,"count":50}
        """)
        XCTAssertEqual(model.runtimeScores(for: game).map(\.id), [other.id, current])
        XCTAssertEqual(model.runtimeScores(for: game).map(\.inUse), [false, true])
        XCTAssertEqual(model.bestScore(for: game.id)?.score, 4, "The unknown runtime does not count")
    }

    func testTheRuntimesPageHasTheScoreOfEachRuntime() throws {
        let (model, game) = model()
        let runtime = model.defaultRuntime(for: game.id)
        model.compatibilityScores = try scores(game, #""\#(runtime.id)":{"score":3,"count":2}"#)
        XCTAssertEqual(model.runtimeScore(.installed(runtime), for: game.id)?.score, 3)
        XCTAssertEqual(model.runtimeScore(.useDefault, for: game.id)?.reports, "2 reports")
        XCTAssertNil(model.runtimeScore(.available(.highballArm64), for: game.id))
        XCTAssertNil(model.runtimeScore(.installed(runtime), for: model.games[1].id), "Another game")
        XCTAssertEqual(model.bestScore(for: game.id, family: runtime.family)?.score, 3)
        XCTAssertNil(model.bestScore(for: game.id, family: .fex))
    }

    func testAGameWithoutARecipeHasThePageOnlyWithAScoreOrAfterAStart() throws {
        let (model, game) = model()
        XCTAssertFalse(model.detailActions(for: game).contains(.compatibility))
        model.compatibilityScores = try scores(game, #""x":{"score":4,"count":1}"#)
        XCTAssertTrue(model.detailActions(for: game).contains(.compatibility))
        model.openCompatibility(game)
        XCTAssertEqual(model.compatibilityRows(for: game), [])
        model.move(.down); model.confirm()                  // No rows: nothing happens
        XCTAssertEqual(model.screen, .compatibility(game.id))
        model.playHistory.record(game.id)
        XCTAssertEqual(model.compatibilityRows(for: game), [.report])
    }

    func testAMissingRuntimeIsATaskThatOpensItsRow() throws {
        let (model, game) = model()
        let needed = try XCTUnwrap(RuntimeDownload.catalog.first { $0.id != model.runtime(for: game).id })
        GameRecipes.current.recipes[game.id.uppercased()] = .init(runtime: needed.id, why: "Test")
        XCTAssertEqual(model.compatibilityRows(for: game),
                       [.task(.downloadRuntime(id: needed.id, name: needed.name)), .changes(1)])
        model.openCompatibility(game)
        model.move(.down); model.move(.down)
        model.confirm()
        XCTAssertEqual(model.screen, .compatibilityChanges(game.id))
        XCTAssertEqual(model.compatibilityReport(for: game).sections.map(\.title), ["Changes", "Why", "Technical details"])
        model.back(); model.move(.up); model.confirm()
        XCTAssertEqual(model.screen, .runtimes(game.id))
    }
}
