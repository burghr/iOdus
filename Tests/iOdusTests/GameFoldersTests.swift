import XCTest
@testable import iOdus

@MainActor
final class GameFoldersTests: XCTestCase {
    private var temp: URL!
    private var defaults: UserDefaults!
    private let suite = "iodus-folders-\(UUID().uuidString)"
    private var state: URL { temp.appendingPathComponent("state.json") }
    private var volumes: URL { temp.appendingPathComponent("Volumes") }

    override func setUp() async throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)").resolvingSymlinksInPath()
        defaults = UserDefaults(suiteName: suite)
        _ = try folder("Games")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: temp)
        defaults.removePersistentDomain(forName: suite)
    }

    private func folder(_ path: String) throws -> URL {
        let url = temp.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func game(_ path: String, id: String) throws -> URL {
        let url = try folder(path)
        try "<Game><StoreId>\(id)</StoreId></Game>".write(to: url.appendingPathComponent("MicrosoftGame.Config"),
                                                         atomically: true, encoding: .utf8)
        return url
    }

    private func manager() -> DownloadManager {
        let manager = DownloadManager(stateFile: state, installRoot: temp.appendingPathComponent("Games", isDirectory: true),
                                      volumes: volumes.path)
        manager.defaults = defaults
        return manager
    }

    func testAddChooseAndRemove() throws {
        let manager = manager()
        let first = manager.installRoot, second = try folder("Volumes/SSD/Games")
        XCTAssertNil(manager.addFolder(second))
        XCTAssertNotNil(manager.addFolder(second), "One time only")
        XCTAssertNotNil(manager.addFolder(try game("Games/DREDGE", id: "9MSVVM5NS9L6")), "The folder of one game")
        XCTAssertNotNil(manager.addFolder(temp.appendingPathComponent("Missing")))
        XCTAssertEqual(manager.folders, [first, second])
        XCTAssertEqual(manager.installRoot, first, "A new folder does not become the default by itself")

        manager.setInstallRoot(second)
        XCTAssertEqual(manager.availableFolders, [second, first])
        XCTAssertEqual(defaults.string(forKey: DownloadManager.installRootKey), second.path)
        XCTAssertEqual(defaults.stringArray(forKey: DownloadManager.foldersKey), [first.path, second.path])
        manager.removeFolder(second)
        XCTAssertEqual(manager.folders.count, 2, "The default folder stays")
        manager.removeFolder(first)
        XCTAssertEqual(manager.folders, [second])
    }

    func testTheInstallGoesToTheChosenFolder() throws {
        let manager = manager()
        let second = try folder("Second")
        XCTAssertNil(manager.addFolder(second))
        XCTAssertEqual(manager.destination(for: "DREDGE", productId: "A").path, temp.path + "/Games/DREDGE")
        XCTAssertEqual(manager.destination(for: "DREDGE", productId: "A", in: second).path, temp.path + "/Second/DREDGE")
    }

    func testRescanReadsEachFolder() throws {
        let manager = manager()
        _ = try game("Games/DREDGE", id: "9MSVVM5NS9L6")
        _ = try game("Second/Hades II", id: "9PCR3Z2MSM4T")
        let second = temp.appendingPathComponent("Second", isDirectory: true)
        XCTAssertNil(manager.addFolder(second))
        XCTAssertEqual(manager.rescan(titles: [:]).added.map(\.title), ["DREDGE", "Hades II"])
        XCTAssertEqual(manager.gameCount(in: second), 1)
        manager.removeFolder(second)
        XCTAssertNotNil(manager.installs["9PCR3Z2MSM4T"], "The games of a removed folder stay installed")
    }

    func testAGameOnADriveThatIsNotConnectedStaysInTheList() throws {
        // A folder listing gives the /private form of the temporary folder, so the record has it too.
        temp = URL(fileURLWithPath: "/private" + temp.path, isDirectory: true)
        let first = manager()
        let drive = volumes.appendingPathComponent("SSD"), away = temp.appendingPathComponent("SSD-away")
        _ = try game("Volumes/SSD/Games/DREDGE", id: "9MSVVM5NS9L6")
        let second = drive.appendingPathComponent("Games", isDirectory: true)
        XCTAssertNil(first.addFolder(second))
        _ = first.rescan(titles: [:])

        try FileManager.default.moveItem(at: drive, to: away)
        let later = manager()
        XCTAssertEqual(later.installState(for: "9MSVVM5NS9L6"), .installed)
        XCTAssertEqual(later.missingDrive(second.path), "SSD")
        XCTAssertNil(later.missingDrive(later.installRoot.path))
        XCTAssertThrowsError(try later.uninstall("9MSVVM5NS9L6"), "Without the drive, the files would stay")
        XCTAssertNotNil(later.installs["9MSVVM5NS9L6"])
        XCTAssertFalse(first.availableFolders.contains(second))
        _ = first.rescan(titles: [:])
        XCTAssertNotNil(first.installs["9MSVVM5NS9L6"])

        // The drive is connected, but the player deleted the game.
        try FileManager.default.moveItem(at: away, to: drive)
        try FileManager.default.removeItem(at: second.appendingPathComponent("DREDGE"))
        XCTAssertNil(manager().installs["9MSVVM5NS9L6"])
    }

    func testThePageAndTheInstallPrompt() throws {
        let model = AppModel()
        model.startDemo()
        model.downloads.defaults = defaults
        let first = model.downloads.installRoot, second = try folder("Second")
        for extra in model.downloads.folders where extra != first { model.downloads.removeFolder(extra) }
        XCTAssertNil(model.downloads.addFolder(second))

        model.stack = [.home, .settings]
        model.openGameFolders()
        XCTAssertEqual(model.screen, .gameFolders)
        model.xPressed()
        XCTAssertEqual(model.downloads.folders.count, 2, "X does not remove the default folder")
        model.move(.down)
        XCTAssertEqual(model.focusedGameFolder, second)
        model.move(.down); model.move(.down)
        XCTAssertNil(model.focusedGameFolder, "The last row adds a folder")
        model.move(.up)

        var prompt = InstallPrompt(game: try XCTUnwrap(model.games.first))
        model.setFolder(first, of: &prompt)
        model.installPrompt = prompt
        model.move(.down)
        XCTAssertEqual(model.installPrompt?.folder, second)
        XCTAssertTrue(try XCTUnwrap(model.installPrompt?.destination).contains("/Second/"))
        model.move(.down)
        XCTAssertEqual(model.installPrompt?.folder, first, "The list starts again")
        var signOut = InstallPrompt(game: Game(id: "", title: "Sign out", publisher: ""))
        signOut.stage = .signOut
        model.installPrompt = signOut
        model.move(.down)
        XCTAssertEqual(model.installPrompt, signOut, "Other prompts have no folder")
        model.installPrompt = nil

        model.confirm()
        XCTAssertEqual(model.downloads.installRoot, second)
        model.move(.up)
        model.xPressed()
        XCTAssertEqual(model.downloads.folders, [second])
    }
}
