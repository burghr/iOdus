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

    func testContentIdComparisonIsCaseInsensitiveAndRequiresBothIDs() {
        XCTAssertFalse(GameUpdateChecker.isUpdateAvailable(
            installedContentId: "9149EF43-D1A0-4AD2-9B31-69E73AF8B8AC",
            latestContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac"))
        XCTAssertTrue(GameUpdateChecker.isUpdateAvailable(
            installedContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            latestContentId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"))
        XCTAssertFalse(GameUpdateChecker.isUpdateAvailable(
            installedContentId: "",
            latestContentId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"))
        XCTAssertFalse(GameUpdateChecker.isUpdateAvailable(
            installedContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            latestContentId: ""))
    }

    func testCheckUpdatesSkipsEmptyAndActiveAndHandlesErrors() async {
        let installs = [
            InstalledGame(productId: "9A", title: "Outdated", contentId: "old-id", path: "/Games/A", installedAt: Date()),
            InstalledGame(productId: "9B", title: "Current", contentId: "same-id", path: "/Games/B", installedAt: Date()),
            InstalledGame(productId: "9C", title: "Rescanned", contentId: "", path: "/Games/C", installedAt: Date()),
            InstalledGame(productId: "9D", title: "Downloading", contentId: "old-id", path: "/Games/D", installedAt: Date()),
            InstalledGame(productId: "9E", title: "Failing", contentId: "old-id", path: "/Games/E", installedAt: Date()),
        ]
        let updates = await GameUpdateChecker.checkUpdates(installs: installs, activeTaskIDs: ["9D"]) { id in
            if id == "9E" { throw BackendError.failed("Network error") }
            let cid = id == "9A" ? "new-id" : "same-id"
            return InstallPlan(
                schema: 1,
                rootProductId: id,
                market: "US",
                status: "ready",
                choices: [
                    InstallChoice(productId: id, contentId: cid, title: id, platform: "Windows.Desktop",
                                  packageFormat: "MSIXVC", kind: "Game", supported: true,
                                  downloadBytes: 1234, installBytes: nil)
                ])
        }
        XCTAssertEqual(updates.keys.sorted(), ["9A"])
        XCTAssertEqual(updates["9A"]?.choice.contentId, "new-id")
    }

    func testDetectsUpdateWhenContentIdUnchangedButStorePackageOrDateChanged() throws {
        let installedAt = try XCTUnwrap(Catalog.parseDate("2026-12-03T01:38:43.951717Z"))
        let newerModified = try XCTUnwrap(Catalog.parseDate("2026-12-03T02:25:06.8413253Z"))
        let olderModified = try XCTUnwrap(Catalog.parseDate("2026-12-02T10:00:00Z"))

        // Legacy install without packageId/wuBundleId: newer LastModifiedDate triggers update
        // even when ContentId is identical (e.g. eFootball Store update).
        let legacyInstall = InstalledGame(
            productId: "9NT1ZBBV6WH6", title: "eFootball",
            contentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            path: "/Games/eFootball", installedAt: installedAt)
        let newerMeta = StorePackageMetadata(
            productId: "9NT1ZBBV6WH6", contentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            packageId: "pkg-2", wuBundleId: "wu-2", lastModified: newerModified)
        XCTAssertTrue(GameUpdateChecker.isUpdateAvailable(
            install: legacyInstall, latestContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac", storeMeta: newerMeta))

        let olderMeta = StorePackageMetadata(
            productId: "9NT1ZBBV6WH6", contentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            packageId: "pkg-1", wuBundleId: "wu-1", lastModified: olderModified)
        XCTAssertFalse(GameUpdateChecker.isUpdateAvailable(
            install: legacyInstall, latestContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac", storeMeta: olderMeta))

        // Install with recorded packageId/wuBundleId: ignores listing-only LastModifiedDate changes
        // when packageId and wuBundleId still match, and triggers when either changes.
        let trackedInstall = InstalledGame(
            productId: "9NT1ZBBV6WH6", title: "eFootball",
            contentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            path: "/Games/eFootball", installedAt: installedAt,
            packageId: "pkg-1", wuBundleId: "wu-1")
        let listingOnlyBump = StorePackageMetadata(
            productId: "9NT1ZBBV6WH6", contentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
            packageId: "pkg-1", wuBundleId: "wu-1", lastModified: newerModified)
        XCTAssertFalse(GameUpdateChecker.isUpdateAvailable(
            install: trackedInstall, latestContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac", storeMeta: listingOnlyBump))
        XCTAssertTrue(GameUpdateChecker.isUpdateAvailable(
            install: trackedInstall, latestContentId: "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac", storeMeta: newerMeta))
    }

    func testParsePackageMetadataFromDisplayCatalog() throws {
        let json: [String: Any] = [
            "ProductId": "9nt1zbbv6wh6",
            "LastModifiedDate": "2026-12-03T02:25:06.8413253Z",
            "DisplaySkuAvailabilities": [[
                "Sku": [
                    "Properties": [
                        "Packages": [
                            [
                                "PackageFormat": "XVC",
                                "ContentId": "xbox-cid",
                                "PackageId": "xbox-pkg",
                                "PlatformDependencies": [["PlatformName": "Windows.Xbox"]],
                            ],
                            [
                                "PackageFormat": "MSIXVC",
                                "ContentId": "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac",
                                "PackageId": "7aa4b213-b729-4a18-925a-22fd2e488fef",
                                "PlatformDependencies": [["PlatformName": "Windows.Desktop"]],
                                "FulfillmentData": ["WuBundleId": "345569d9-dbe6-4359-ab42-086bfc432d08"],
                            ],
                        ]
                    ]
                ]
            ]]
        ]
        let meta = try XCTUnwrap(Catalog.parsePackageMetadata(json))
        XCTAssertEqual(meta.productId, "9NT1ZBBV6WH6")
        XCTAssertEqual(meta.contentId, "9149ef43-d1a0-4ad2-9b31-69e73af8b8ac")
        XCTAssertEqual(meta.packageId, "7aa4b213-b729-4a18-925a-22fd2e488fef")
        XCTAssertEqual(meta.wuBundleId, "345569d9-dbe6-4359-ab42-086bfc432d08")
        XCTAssertNotNil(meta.lastModified)
    }
}

@MainActor
final class GameUpdateDownloadTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-upd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func fakeCLI(exit code: Int, final phase: String) throws -> XodusCLI {
        let url = root.appendingPathComponent("fake-cli")
        let p = { (seq: Int, phase: String, done: Int) in
            #"echo 'NEXUS_PROGRESS {"schema":1,"event":"progress","sequence":\#(seq),"phase":"\#(phase)","paused":false,"canPause":true,"completedBytes":\#(done),"totalBytes":100,"bytesPerSecond":5}'"#
        }
        let script = """
        #!/bin/sh
        mkdir -p "$3"
        \(p(1, "metadata", 0))
        \(p(2, "downloading", 50))
        \(p(3, phase, 100))
        exit \(code)
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return XodusCLI(url: url)
    }

    func testEnqueueUpdateReusesExistingFolderAndUpdatesContentId() async throws {
        let cli = try fakeCLI(exit: 0, final: "complete")
        let gamesDir = root.appendingPathComponent("Games")
        let manager = DownloadManager(stateFile: root.appendingPathComponent("state.json"), installRoot: gamesDir)
        manager.cli = cli

        let game = Game(id: "9NT1ZBBV6WH6", title: "eFootball", publisher: "Konami")
        let oldChoice = InstallChoice(productId: game.id, contentId: "old-content-id", title: game.title,
                                      platform: "Windows.Desktop", packageFormat: "MSIXVC", kind: "Game",
                                      supported: true, downloadBytes: 100, installBytes: nil)
        manager.enqueue(game: game, choice: oldChoice)
        for _ in 0..<100 where manager.task(game.id)?.status != .complete {
            try await Task.sleep(for: .milliseconds(50))
        }
        let originalPath = manager.installs[game.id]?.path
        XCTAssertEqual(manager.installs[game.id]?.contentId, "old-content-id")

        let newChoice = InstallChoice(productId: game.id, contentId: "new-content-id", title: game.title,
                                      platform: "Windows.Desktop", packageFormat: "MSIXVC", kind: "Game",
                                      supported: true, downloadBytes: 100, installBytes: nil)
        manager.enqueueUpdate(game: game, choice: newChoice)
        XCTAssertEqual(manager.task(game.id)?.isGameUpdate, true)
        XCTAssertEqual(manager.task(game.id)?.destination, originalPath)

        for _ in 0..<100 where manager.task(game.id)?.status != .complete {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(manager.installState(for: game.id), .installed)
        XCTAssertEqual(manager.installs[game.id]?.path, originalPath)
        XCTAssertEqual(manager.installs[game.id]?.contentId, "new-content-id")
    }

    func testDetailActionsIncludeUpdateOnlyWhenUpdateAvailable() {
        let model = AppModel()
        let game = Game(id: "9TESTGAME123", title: "Test Game", publisher: "Pub", installState: .installed)
        XCTAssertFalse(model.detailActions(for: game).contains(.update))

        model.gameUpdates[game.id] = GameUpdate(
            choice: InstallChoice(
                productId: game.id, contentId: "new-id", title: game.title,
                platform: "Windows.Desktop", packageFormat: "MSIXVC", kind: "Game",
                supported: true, downloadBytes: 500, installBytes: nil),
            packageId: "pkg-2", wuBundleId: "wu-2", lastModified: nil)
        let actions = model.detailActions(for: game)
        XCTAssertTrue(actions.contains(.update))
        XCTAssertEqual(actions.prefix(2), [.primary, .update])
    }
}
