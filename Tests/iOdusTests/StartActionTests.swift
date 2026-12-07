import XCTest
@testable import iOdus

final class StartActionTests: XCTestCase {
    func testParse() {
        XCTAssertNil(StartAction.parse(["iOdus", "--windowed"]))
        XCTAssertEqual(StartAction.parse(["iOdus", "--windowed", "--play", "9msvvm5ns9l6"]), .play("9MSVVM5NS9L6"))
        XCTAssertEqual(StartAction.parse(["iOdus", "--install", "9NR1R1XWLCNB"]), .install("9NR1R1XWLCNB"))
        XCTAssertNil(StartAction.parse(["iOdus", "--play"]), "No product ID")
        XCTAssertNil(StartAction.parse(["iOdus", "--play", "--windowed"]), "An option is not a product ID")
    }

    func testSwitches() {
        XCTAssertNil(TestSwitches.metalBackend([:]))
        XCTAssertEqual(TestSwitches.metalBackend(["IODUS_METAL": "3"]), .metal3)
        XCTAssertEqual(TestSwitches.metalBackend(["IODUS_METAL": "4"]), .metal4)
        XCTAssertEqual(TestSwitches.frameLog([:]), [:])
        XCTAssertEqual(TestSwitches.frameLog(["IODUS_FRAME_LOG": "1"])["MTL_HUD_LOG_ENABLED"], "1")
    }

    func testLogHeader() {
        let header = GameLauncher.logHeader(version: "0.1.17", runtime: "crossover-26.3-d3dm4", metal4: true, dlss: false, offline: false)
        XCTAssertEqual(header, "iOdus start: version=0.1.17 runtime=crossover-26.3-d3dm4 metal=4 dlss=off offline=no")
        XCTAssertFalse(GameLauncher.logHeader(version: nil, runtime: "x", metal4: nil, dlss: true, offline: true).contains("metal="))
        XCTAssertEqual(GameLauncher.lastMessage(log: header + "\nthe game failed\n"), "the game failed")
        XCTAssertEqual(GameLauncher.lastMessage(log: header + "\n"), XodusCLI.message(from: ""), "The header is not an error")
    }

    @MainActor
    func testTheActionRunsOneTimeAndOnlyForAGameThatFits() throws {
        let model = AppModel()
        model.startDemo()
        let installed = try XCTUnwrap(model.games.first { $0.installState == .installed })
        let missing = try XCTUnwrap(model.games.first { $0.installState == .notInstalled })
        model.stack = [.home]

        model.startAction = .play("UNKNOWN")
        model.runStartAction()
        XCTAssertEqual(model.stack, [.home])
        XCTAssertNil(model.startAction)

        model.startAction = .play(missing.id)
        model.runStartAction()
        XCTAssertEqual(model.stack, [.home, .detail(missing.id)])
        XCTAssertEqual(model.toast, "\(missing.title) is not installed.")

        model.startAction = .play(installed.id)
        model.runStartAction()
        XCTAssertEqual(model.toast, "Demo mode cannot start games.", "The same checks as A on the game page")

        model.toast = nil
        model.runStartAction()
        XCTAssertNil(model.toast, "The action does not run again")
    }
}
