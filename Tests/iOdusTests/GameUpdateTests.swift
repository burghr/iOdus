import XCTest
@testable import iOdus

final class GameUpdateCheckerTests: XCTestCase {
    func testVersionParsedFromMicrosoftGameConfig() {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <Game configVersion="0">
          <Identity Name="KonamiDigitalEntertainmen.PES2022" Publisher="CN=123" Version="6.1.0.0"/>
          <StoreId>9NT1ZBBV6WH6</StoreId>
        </Game>
        """
        XCTAssertEqual(GameConfig.version(fromConfig: Data(xml.utf8)), "6.1.0.0")
        XCTAssertNil(GameConfig.version(fromConfig: Data("<Game/>".utf8)))
    }

    func testVersionsCompareAsNumbers() {
        XCTAssertTrue(GameUpdateChecker.isNewer("1.10.0.0", than: "1.9.0.0"))
        XCTAssertFalse(GameUpdateChecker.isNewer("1.9.0.0", than: "1.10.0.0"))
        XCTAssertFalse(GameUpdateChecker.isNewer("1.9.0.0", than: "1.9.0.0"))
        for bad in ["", "1.2.3", "1.2.3.x", "1.2.3.", "1.2.3.-4", "1.2.3.4.5"] {
            XCTAssertNil(GameUpdateChecker.parse(bad), bad)
            XCTAssertFalse(GameUpdateChecker.isNewer(bad, than: "1.0.0.0"), bad)
        }
    }

    func testTheRecordedVersionCountsWhenTheConfigKeepsAnOldOne() {
        XCTAssertEqual(GameUpdateChecker.installedVersion(config: "1.0.0.0", recorded: "1.2.0.0"), "1.2.0.0")
        XCTAssertEqual(GameUpdateChecker.installedVersion(config: "1.3.0.0", recorded: "1.2.0.0"), "1.3.0.0")
        XCTAssertEqual(GameUpdateChecker.installedVersion(config: nil, recorded: "1.2.0.0"), "1.2.0.0")
        XCTAssertNil(GameUpdateChecker.installedVersion(config: "beta", recorded: nil))
    }

    func testAGameWithoutAnAnswerIsNotUpToDate() throws {
        let json = #"{"schema":1,"packages":[{"productId":"9A","contentId":"a","version":"1.1.0.0"},{"productId":"9B","contentId":"b","version":"2.0.0.0"}],"failed":[{"productId":"9C","error":"offline"}]}"#
        let latest = try JSONDecoder().decode(PackageVersions.self, from: Data(json.utf8))
        let result = GameUpdateChecker.compare(
            installed: ["9A": "1.0.0.0", "9B": "2.0.0.0", "9C": "1.0.0.0", "9D": "1.0.0.0"], latest: latest)
        XCTAssertEqual(result.updates, ["9A": GameUpdate(version: "1.1.0.0", installed: "1.0.0.0")])
        XCTAssertEqual(result.current, ["9B"])
        XCTAssertEqual(result.failed["9C"], "offline")
        XCTAssertNotNil(result.failed["9D"])
    }
}

@MainActor
final class GameUpdateDownloadTests: XCTestCase {
    private var root: URL!
    private let game = Game(id: "9NT1ZBBV6WH6", title: "eFootball", publisher: "Konami")

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func choice(_ contentId: String = "content-id") -> InstallChoice {
        InstallChoice(productId: game.id, contentId: contentId, title: game.title, platform: "Windows.Desktop",
                      packageFormat: "MSIXVC", kind: "Game", supported: true, downloadBytes: 100, installBytes: nil)
    }

    /// A backend that ends as `body` says. $3 is the game folder.
    private func cli(_ body: String) throws -> XodusCLI {
        let url = root.appendingPathComponent("fake-cli")
        let script = "#!/bin/sh\nmkdir -p \"$3\"\n" + body + "\n"
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return XodusCLI(url: url)
    }

    private let complete = #"""
    touch "$3/.xodus-streaming.msixvc"; echo '<Game/>' > "$3/MicrosoftGame.Config"; rm -f "$3/.nexus-update-incomplete-v1"
    echo 'NEXUS_PROGRESS {"schema":1,"event":"progress","sequence":1,"phase":"complete","paused":false,"canPause":false,"completedBytes":100,"totalBytes":100,"bytesPerSecond":0}'
    """#

    private func wait(_ manager: DownloadManager, for status: DownloadStatus) async throws {
        for _ in 0..<200 where manager.task(game.id)?.status != status { try await Task.sleep(for: .milliseconds(25)) }
        XCTAssertEqual(manager.task(game.id)?.status, status)
    }

    private func installed() async throws -> DownloadManager {
        let manager = DownloadManager(stateFile: root.appendingPathComponent("state.json"),
                                      installRoot: root.appendingPathComponent("Games"))
        manager.cli = try cli(complete)
        manager.enqueue(game: game, choice: choice())
        try await wait(manager, for: .complete)
        return manager
    }

    func testAnUpdateUsesTheFolderOfTheGameAndRecordsTheVersion() async throws {
        let manager = try await installed()
        let path = manager.installs[game.id]?.path
        XCTAssertTrue(manager.enqueueUpdate(game: game, choice: choice("new-id"), version: "1.1.0.0"))
        XCTAssertEqual(manager.task(game.id)?.destination, path)
        XCTAssertNotEqual(manager.installState(for: game.id), .installed)
        XCTAssertFalse(manager.enqueueUpdate(game: game, choice: choice("new-id"), version: "1.1.0.0"), "It is in the queue.")
        XCTAssertTrue(manager.updatableGames.isEmpty)
        try await wait(manager, for: .complete)
        XCTAssertEqual(manager.installState(for: game.id), .installed)
        XCTAssertEqual(manager.installs[game.id]?.path, path)
        XCTAssertEqual(manager.installs[game.id]?.contentId, "new-id")
        XCTAssertEqual(manager.installs[game.id]?.packageVersion, "1.1.0.0")
        XCTAssertEqual(manager.updatableGames, [game.id])
    }

    func testAFailedUpdateThatChangedNothingLeavesTheGamePlayable() async throws {
        let manager = try await installed()
        manager.cli = try cli("echo 'not enough free disk space' >&2; exit 1")
        manager.enqueueUpdate(game: game, choice: choice(), version: "1.1.0.0")
        try await wait(manager, for: .failed)
        XCTAssertEqual(manager.installState(for: game.id), .installed)
        XCTAssertNil(manager.installs[game.id]?.packageVersion)
        // Also after a new start of iOdus.
        let again = DownloadManager(stateFile: root.appendingPathComponent("state.json"), installRoot: root.appendingPathComponent("Games"))
        XCTAssertEqual(again.task(game.id)?.isGameUpdate, true)
        XCTAssertEqual(again.installState(for: game.id), .installed)
    }

    func testAnUpdateThatChangedFilesBlocksTheGameUntilItIsComplete() async throws {
        let manager = try await installed()
        manager.cli = try cli(#"touch "$3/.nexus-update-incomplete-v1"; exit 1"#)
        manager.enqueueUpdate(game: game, choice: choice(), version: "1.1.0.0")
        try await wait(manager, for: .failed)
        XCTAssertNotEqual(manager.installState(for: game.id), .installed)
        manager.cli = try cli(complete)
        XCTAssertTrue(manager.enqueueUpdate(game: game, choice: choice(), version: "1.1.0.0"))
        try await wait(manager, for: .complete)
        XCTAssertEqual(manager.installState(for: game.id), .installed)
    }

    func testAStoppedUpdateDoesNotBlockTheUninstall() async throws {
        let manager = try await installed()
        manager.cli = try cli("exit 1")
        manager.enqueueUpdate(game: game, choice: choice(), version: nil)
        try await wait(manager, for: .failed)
        try manager.uninstall(game.id)
        XCTAssertNil(manager.task(game.id))
        XCTAssertEqual(manager.installState(for: game.id), .notInstalled)
    }

    func testAGameWithoutPackageDataCannotUpdate() async throws {
        let manager = try await installed()
        let path = try XCTUnwrap(manager.installs[game.id]?.path)
        try FileManager.default.removeItem(atPath: path + "/.xodus-streaming.msixvc")
        XCTAssertFalse(manager.canUpdate(game.id))
        XCTAssertFalse(manager.enqueueUpdate(game: game, choice: choice(), version: "1.1.0.0"))
        XCTAssertTrue(manager.updatableGames.isEmpty)
    }

    func testAnAddOnIsNotInTheUpdateCheck() throws {
        let folder = root.appendingPathComponent("Games/Game/DLC")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: folder.path + "/.xodus-streaming.msixvc", contents: nil)
        let state = #"{"tasks":[],"installs":{"9ADDON":{"productId":"9ADDON","title":"Add-on","contentId":"a","path":"\#(folder.path)","installedAt":0,"parentId":"9GAME"}}}"#
        let file = root.appendingPathComponent("addon.json")
        try state.write(to: file, atomically: true, encoding: .utf8)
        let manager = DownloadManager(stateFile: file, installRoot: root.appendingPathComponent("Games"))
        XCTAssertNotNil(manager.installs["9ADDON"], "A state file without the new fields still loads.")
        XCTAssertTrue(manager.updatableGames.isEmpty)
    }

    func testAFailedCheckKeepsTheKnownUpdateAndAVersionIsAnnouncedOneTime() {
        let key = AppModel.announcedUpdatesKey
        let before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        let model = AppModel()
        model.notificationStore = NotificationStore(file: root.appendingPathComponent("notifications.json"))
        let installedGame = Game(id: "9TESTGAME123", title: "Test Game", publisher: "Pub", installState: .installed)
        XCTAssertFalse(model.detailActions(for: installedGame).contains(.update))

        let update = GameUpdate(version: "1.1.0.0", installed: "1.0.0.0")
        model.apply(.init(updates: [installedGame.id: update]))
        model.apply(.init(updates: [installedGame.id: update]))
        XCTAssertEqual(model.notifications.count, 1)
        XCTAssertTrue(model.detailActions(for: installedGame).contains(.update))

        model.apply(.init(failed: [installedGame.id: "offline"]))
        XCTAssertEqual(model.gameUpdates[installedGame.id], update)
        model.apply(.init(current: [installedGame.id]))
        XCTAssertNil(model.gameUpdates[installedGame.id])
    }
}
