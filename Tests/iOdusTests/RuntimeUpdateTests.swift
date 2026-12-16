import XCTest
@testable import iOdus

/// The question before a game start when the runtime of the game has a newer release.
@MainActor
final class RuntimeUpdateTests: XCTestCase {
    private let game = Game(id: "9TESTRUNTIME", title: "Test Game", publisher: "", installState: .installed)

    /// A model with one installed runtime; the catalog has release 7 of it.
    private func makeModel(installed release: Int) throws -> AppModel {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-runtime-update-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("crossover-26.3")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("""
        {"id": "crossover-26.3", "name": "CrossOver 26.3 Wine", "wineVersion": "11.0", "release": \(release),
         "wine": "bin/wine", "wineserver": "bin/wineserver", "components": [], "overrides": {}}
        """.utf8).write(to: root.appendingPathComponent("runtime.json"))
        let suite = "iodus-runtime-update-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let model = AppModel()
        model.runtimes = RuntimeCatalog.discover(folder: folder, prefixes: folder.appendingPathComponent("Prefixes"))
        model.runtimeChoice = RuntimeChoice(defaults: defaults)
        model.runtimeChoice.setGame(game.id, "crossover-26.3")
        var download = RuntimeDownload(id: "crossover-26.3", name: "CrossOver 26.3 Wine", wineVersion: "11.0", release: 7,
                                       url: URL(fileURLWithPath: "/nonexistent"), sha256: "", size: 1, unpackedBytes: 1)
        download.d3dmetal = RuntimeDownload.d3dmetal3
        model.runtimeDownloadCatalog = [download]
        return model
    }

    func testAnOldRuntimeAsksBeforeTheStart() throws {
        let model = try makeModel(installed: 6)
        let update = try XCTUnwrap(model.runtimeUpdate(for: game))
        XCTAssertEqual(update.release, 7)
        XCTAssertTrue(try XCTUnwrap(model.runtimeUpdateNote(for: game)).contains("release 7"))
        XCTAssertTrue(model.askForRuntimeUpdate(game))
        XCTAssertEqual(model.installPrompt?.stage, .runtimeUpdate(update, installed: 6))
        XCTAssertEqual(model.installPrompt?.buttonCount, 3)
    }

    func testPlayNowSkipsOnlyThisRelease() throws {
        let model = try makeModel(installed: 6)
        model.skippedRuntimeUpdates = ["crossover-26.3-7"]
        XCTAssertFalse(model.askForRuntimeUpdate(game))
        XCTAssertNil(model.installPrompt)
        XCTAssertNotNil(model.runtimeUpdateNote(for: game), "The note on the game page stays.")
        model.skippedRuntimeUpdates = ["crossover-26.3-6"]
        XCTAssertTrue(model.askForRuntimeUpdate(game))
    }

    func testACurrentRuntimeDoesNotAsk() throws {
        let model = try makeModel(installed: 7)
        XCTAssertNil(model.runtimeUpdate(for: game))
        XCTAssertNil(model.runtimeUpdateNote(for: game))
        XCTAssertFalse(model.askForRuntimeUpdate(game))
    }

    func testARuntimeThatTheGameDoesNotUseDoesNotAsk() throws {
        let model = try makeModel(installed: 6)
        model.runtimeChoice.setGame(game.id, "gptk-3.0-3")
        XCTAssertNil(model.runtimeUpdate(for: game))
    }

    func testAGameWaitsWhileItsRuntimeIsReplaced() throws {
        let model = try makeModel(installed: 6)
        XCTAssertNil(model.runtimeInstallBlock(game))
        model.runtimeDownload = RuntimeDownloadState(id: "crossover-26.3-d3dm4")
        XCTAssertNil(model.runtimeInstallBlock(game))
        model.runtimeDownload = RuntimeDownloadState(id: "crossover-26.3")
        XCTAssertNotNil(model.runtimeInstallBlock(game))
    }

    func testAnUpdateShowsInTheRowOfTheInstalledRuntime() throws {
        let model = try makeModel(installed: 6)
        let rows = model.runtimeRows(for: nil, family: .d3dmetal)
        let mine = rows.filter {
            switch $0 {
            case .installed(let runtime): runtime.id == "crossover-26.3"
            case .available(let download): download.id == "crossover-26.3"
            case .useDefault: false
            }
        }
        XCTAssertEqual(mine.count, 1)
        let row = try XCTUnwrap(mine.first)
        XCTAssertEqual(model.runtimeRowUpdate(row, for: nil)?.release, 7)
        XCTAssertNil(model.runtimeRowUpdate(row, for: game.id), "A game page only chooses a runtime.")
        // The progress stays in the same row.
        model.runtimeDownload = RuntimeDownloadState(id: "crossover-26.3", installing: true)
        XCTAssertEqual(model.runtimeRows(for: nil, family: .d3dmetal).count, rows.count)
    }

    func testACurrentRuntimeHasNoUpdateInItsRow() throws {
        let model = try makeModel(installed: 7)
        XCTAssertTrue(model.runtimeRows(for: nil, family: .d3dmetal).allSatisfy { model.runtimeRowUpdate($0, for: nil) == nil })
    }
}
