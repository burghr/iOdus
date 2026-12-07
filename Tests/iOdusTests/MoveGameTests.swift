import XCTest
@testable import iOdus

/// All folders are temporary. No real game or the real state file is touched.
/// With IODUS_MOVE_TARGET (a folder on another drive), the moves go to that drive.
@MainActor
final class MoveGameTests: XCTestCase {
    private var temp: URL!
    private var target: URL!
    private var defaults: UserDefaults!
    private let suite = "iodus-move-\(UUID().uuidString)"
    private let fm = FileManager.default
    private let id = "9MSVVM5NS9L6"
    private var state: URL { temp.appendingPathComponent("state.json") }
    private var game: URL { temp.appendingPathComponent("Games/DREDGE", isDirectory: true) }

    override func setUp() async throws {
        temp = fm.temporaryDirectory.appendingPathComponent("move-\(UUID().uuidString)").resolvingSymlinksInPath()
        let root = ProcessInfo.processInfo.environment["IODUS_MOVE_TARGET"].map { URL(fileURLWithPath: $0) } ?? temp!
        target = root.appendingPathComponent("Target-\(UUID().uuidString)", isDirectory: true)
        defaults = UserDefaults(suiteName: suite)
        try fm.createDirectory(at: game.appendingPathComponent("Data/Empty"), withIntermediateDirectories: true)
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try "<Game/>".write(to: game.appendingPathComponent("MicrosoftGame.config"), atomically: true, encoding: .utf8)
        // Larger than the copy buffer, and not a multiple of it.
        try Data((0..<9_000_001).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) }).write(to: game.appendingPathComponent("Data/big.bin"))
        try Data().write(to: game.appendingPathComponent("Data/zero"))
        try Data("j".utf8).write(to: game.appendingPathComponent(".nexus-streaming-v1.jsonl"))
        try fm.createSymbolicLink(atPath: game.appendingPathComponent("link").path, withDestinationPath: "Data/big.bin")
        let dlc = game.path + "/DLC/A"
        try fm.createDirectory(atPath: dlc, withIntermediateDirectories: true)
        let record = """
        {"installs":{"\(id)":{"productId":"\(id)","title":"DREDGE","contentId":"x","path":"\(game.path)","installedAt":0},\
        "ADDON":{"productId":"ADDON","title":"DLC","contentId":"y","path":"\(dlc)","installedAt":0,"parentId":"\(id)"},\
        "OTHER":{"productId":"OTHER","title":"Other","contentId":"z","path":"\(temp.path)","installedAt":0}},"tasks":[]}
        """
        try record.write(to: state, atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: temp)
        try? fm.removeItem(at: target)
        defaults.removePersistentDomain(forName: suite)
    }

    private func manager(copies: Bool = true) -> DownloadManager {
        let manager = DownloadManager(stateFile: state, installRoot: temp.appendingPathComponent("Games", isDirectory: true))
        manager.defaults = defaults
        manager.renamesOnSameDrive = !copies
        XCTAssertNil(manager.addFolder(target))
        return manager
    }

    private func hidden(_ folder: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(GameCopy.prefix) }
    }

    private func checkMoved(_ manager: DownloadManager, _ data: Data) throws {
        let new = target.appendingPathComponent("DREDGE", isDirectory: true)
        XCTAssertEqual(manager.installs[id]?.path, new.path)
        XCTAssertEqual(manager.installs["ADDON"]?.path, new.path + "/DLC/A")
        XCTAssertEqual(manager.installs["OTHER"]?.path, temp.path)
        XCTAssertFalse(fm.fileExists(atPath: game.path), "The old files are gone")
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("Data/big.bin")), data)
        XCTAssertTrue(fm.fileExists(atPath: new.path + "/Data/zero"))
        XCTAssertTrue(fm.fileExists(atPath: new.path + "/Data/Empty"))
        XCTAssertTrue(fm.fileExists(atPath: new.path + "/.nexus-streaming-v1.jsonl"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: new.path + "/link"), "Data/big.bin")
        XCTAssertEqual(try hidden(target), [])
        XCTAssertEqual(try hidden(game.deletingLastPathComponent()), [])
        XCTAssertNil(manager.move)
        let again = DownloadManager(stateFile: state, installRoot: target)
        XCTAssertEqual(again.installs[id]?.path, new.path, "The state file has the new path")
        XCTAssertTrue(again.rescan(titles: [:]).copies.isEmpty)
    }

    func testAMoveWithACopy() async throws {
        let data = try Data(contentsOf: game.appendingPathComponent("Data/big.bin"))
        let manager = manager()
        XCTAssertEqual(manager.moveFolders(id), [target])
        var seen: [GameMove] = []
        manager.onChange = { if let move = manager.move { seen.append(move) } }
        try await manager.moveGame(id, to: target)
        XCTAssertFalse(seen.isEmpty)
        try checkMoved(manager, data)
    }

    func testAMoveOnTheSameDriveIsARename() async throws {
        let data = try Data(contentsOf: game.appendingPathComponent("Data/big.bin"))
        let manager = manager(copies: false)
        try await manager.moveGame(id, to: target)
        try checkMoved(manager, data)
    }

    func testAStopKeepsTheGame() async throws {
        let manager = manager()
        // The first change comes before the copy starts.
        manager.onChange = { manager.stopMove() }
        do {
            try await manager.moveGame(id, to: target)
            XCTFail("The move must stop")
        } catch is GameCopy.Stopped {}
        XCTAssertEqual(manager.installs[id]?.path, game.path)
        XCTAssertTrue(fm.fileExists(atPath: game.path + "/Data/big.bin"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.path), [], "The copy is gone")
        XCTAssertNil(manager.move)
    }

    func testDuringAMoveTheGameIsLocked() async throws {
        let manager = manager()
        var checked = false
        manager.onChange = { [id] in
            guard manager.move != nil, !checked else { return }
            checked = true
            do {
                try manager.uninstall(id)
                XCTFail("No uninstall during a move")
            } catch {}
            XCTAssertFalse(manager.enqueueAddOn(AddOn(id: "NEW", title: "New", tileArt: nil), gameId: id,
                                                choice: InstallChoice(productId: "NEW", contentId: "n", title: "New", platform: "", packageFormat: "",
                                                                      kind: "", supported: true, downloadBytes: 1, installBytes: 1)))
        }
        try await manager.moveGame(id, to: target)
        XCTAssertTrue(checked)
    }

    func testAFailedCopyKeepsTheGame() async throws {
        // A file that iOdus cannot read stops the copy.
        let locked = game.appendingPathComponent("zz-locked")
        try Data("x".utf8).write(to: locked)
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let manager = manager()
        do {
            try await manager.moveGame(id, to: target)
            XCTFail("The move must fail")
        } catch {}
        XCTAssertEqual(manager.installs[id]?.path, game.path)
        XCTAssertTrue(fm.fileExists(atPath: game.path + "/Data/big.bin"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: target.path), [])
    }

    func testAnExistingFolderIsNotReplaced() async throws {
        let existing = target.appendingPathComponent("DREDGE")
        try fm.createDirectory(at: existing, withIntermediateDirectories: true)
        let manager = manager()
        try await manager.moveGame(id, to: target)
        XCTAssertEqual(manager.installs[id]?.path, target.path + "/DREDGE (\(id))")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: existing.path), [])
    }

    func testTheNextStartRemovesAnInterruptedMove() async throws {
        let left = target.appendingPathComponent(GameCopy.prefix + UUID().uuidString)
        let other = target.appendingPathComponent(GameCopy.prefix + "notes")
        for url in [left, other] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        manager().removeOldMoves()
        for _ in 0..<100 where fm.fileExists(atPath: left.path) { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(fm.fileExists(atPath: left.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path), "Only names that iOdus made")
        XCTAssertTrue(fm.fileExists(atPath: game.path))
    }
}
