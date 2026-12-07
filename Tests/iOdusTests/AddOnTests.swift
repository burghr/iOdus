import XCTest
@testable import iOdus

final class AddOnRulesTests: XCTestCase {
    private func product(_ id: String, kind: String, parents: [String] = []) -> CatalogProduct? {
        Catalog.parse([
            "ProductId": id, "ProductKind": kind,
            "LocalizedProperties": [["ProductTitle": "Title \(id)"]],
            "MarketProperties": [["RelatedProducts": parents.map {
                ["RelatedProductId": $0, "RelationshipType": "addOnParent"]
            } + [["RelatedProductId": "9BUNDLEBUNDL", "RelationshipType": "Bundle"]]]],
        ])
    }

    func testParseReadsOnlyTheAddOnParents() {
        XCTAssertEqual(product("9P0K4G9N4D89", kind: "Durable", parents: ["9n4w31hsmvvd"])?.addOnParents, ["9N4W31HSMVVD"])
        XCTAssertEqual(product("9N4W31HSMVVD", kind: "Game")?.addOnParents, [])
    }

    func testByGameListsOwnedDurablesUnderTheirGame() throws {
        let products = [
            "9N4W31HSMVVD": try XCTUnwrap(product("9N4W31HSMVVD", kind: "Game")),
            "9P0K4G9N4D89": try XCTUnwrap(product("9P0K4G9N4D89", kind: "Durable", parents: ["9N4W31HSMVVD"])),
            "9N56JWNNZL86": try XCTUnwrap(product("9N56JWNNZL86", kind: "Durable", parents: ["9N4W31HSMVVD"])),
            "9CONSUMABLE1": try XCTUnwrap(product("9CONSUMABLE1", kind: "Consumable", parents: ["9N4W31HSMVVD"])),
        ]
        let access: [String: Access] = ["9N4W31HSMVVD": .owned, "9P0K4G9N4D89": .owned,
                                        "9N56JWNNZL86": .owned, "9CONSUMABLE1": .owned]
        let result = AddOnRules.byGame(access: access, products: products)
        XCTAssertEqual(result["9N4W31HSMVVD"]?.map(\.id), ["9N56JWNNZL86", "9P0K4G9N4D89"], "Durables only, by title")
        XCTAssertEqual(result.count, 1)
        XCTAssertTrue(AddOnRules.byGame(access: ["9N4W31HSMVVD": .owned], products: products).isEmpty,
                      "An add-on without access is not listed")
    }

    func testContentRootsIsTheDLCFolderOnDriveZ() throws {
        let game = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-addon-\(UUID().uuidString)/My Game")
        defer { try? FileManager.default.removeItem(at: game.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: game, withIntermediateDirectories: true)
        XCTAssertNil(AddOnRules.contentRoots(gamePath: game.path), "No DLC folder")
        try FileManager.default.createDirectory(at: AddOnRules.folder(gamePath: game.path), withIntermediateDirectories: true)
        let roots = try XCTUnwrap(AddOnRules.contentRoots(gamePath: game.path))
        XCTAssertTrue(roots.hasPrefix("Z:\\"))
        XCTAssertTrue(roots.hasSuffix("\\My Game\\DLC"))
        XCTAssertFalse(roots.contains("/"))
    }

    func testContentRootsRefusesAPathWithASemicolon() throws {
        let game = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-addon-\(UUID().uuidString)/a;b")
        defer { try? FileManager.default.removeItem(at: game.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: AddOnRules.folder(gamePath: game.path), withIntermediateDirectories: true)
        XCTAssertNil(AddOnRules.contentRoots(gamePath: game.path))
    }

    /// The output of `xodus-cli resolve-package 9P0K4G9N4D89 --json --include-dlc` (Legacy of the Forge).
    func testAddOnChoiceIsThePCPackageOfThisGame() throws {
        let json = #"""
        {"choices":[{"contentId":"627a5d34-efee-424f-9197-61215276d4b5","downloadBytes":10612736,"installBytes":null,"kind":"Durable","mainPackageFamilyName":"DeepSilver.77536C3FE941_hmv7qcest37me","packageFormat":"MSIXVC","parentProductId":"9N4W31HSMVVD","platform":"Windows.Desktop","productId":"9P0K4G9N4D89","supported":true,"title":"Legacy of the Forge"},{"contentId":"a0ca2fc4-58e7-46d3-ae86-394b0fc380a5","downloadBytes":10604544,"installBytes":null,"kind":"Durable","mainPackageFamilyName":"DeepSilver.77536C3FE941_hmv7qcest37me","packageFormat":"XVC","parentProductId":"9N4W31HSMVVD","platform":"Windows.Xbox","productId":"9P0K4G9N4D89","supported":false,"title":"Legacy of the Forge"}],"market":"US","rootProductId":"9P0K4G9N4D89","schema":1,"status":"choice"}
        """#
        let plan = try JSONDecoder().decode(InstallPlan.self, from: Data(json.utf8))
        XCTAssertEqual(plan.addOnChoice(parent: "9N4W31HSMVVD")?.contentId, "627a5d34-efee-424f-9197-61215276d4b5")
        XCTAssertNil(plan.addOnChoice(parent: "9OTHERGAME12"), "Never the add-on of another game")
        XCTAssertNil(plan.gameChoice, "An add-on is not a game")

        let licenseOnly = #"{"choices":[],"market":"US","rootProductId":"9N56JWNNZL86","schema":1,"status":"unavailable"}"#
        XCTAssertNil(try JSONDecoder().decode(InstallPlan.self, from: Data(licenseOnly.utf8)).addOnChoice(parent: "9N4W31HSMVVD"))
    }
}

@MainActor
final class AddOnDownloadTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-addon-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// A fake `xodus-cli streaming` that makes the destination and ends complete.
    private func fakeCLI() throws -> XodusCLI {
        let url = root.appendingPathComponent("fake-cli")
        let script = """
        #!/bin/sh
        mkdir -p "$3"
        echo 'NEXUS_PROGRESS {"schema":1,"event":"progress","sequence":1,"phase":"complete","paused":false,"canPause":false,"completedBytes":10,"totalBytes":10,"bytesPerSecond":0}'
        exit 0
        """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return XodusCLI(url: url)
    }

    private let game = Game(id: "9N4W31HSMVVD", title: "Kingdom Come Deliverance II", publisher: "Deep Silver")
    private let gameChoice = InstallChoice(productId: "9N4W31HSMVVD", contentId: "649796c2-99c5-4232-9e04-e79cdb42d6d7",
                                           title: "Kingdom Come: Deliverance II", platform: "Windows.Desktop",
                                           packageFormat: "MSIXVC", kind: "Game", supported: true,
                                           downloadBytes: 10, installBytes: nil)
    private let addOn = AddOn(id: "9P0K4G9N4D89", title: "Legacy of the Forge", tileArt: nil)
    private let addOnChoice = InstallChoice(productId: "9P0K4G9N4D89", contentId: "627a5d34-efee-424f-9197-61215276d4b5",
                                            title: "Legacy of the Forge", platform: "Windows.Desktop",
                                            packageFormat: "MSIXVC", kind: "Durable", supported: true,
                                            downloadBytes: 10, installBytes: nil, parentProductId: "9N4W31HSMVVD")

    private func waitUntil(_ manager: DownloadManager, _ id: String, _ status: DownloadStatus) async throws {
        for _ in 0..<100 {
            if manager.task(id)?.status == status { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Timed out. Task: \(String(describing: manager.task(id)))")
    }

    func testAddOnGoesToTheDLCFolderOfItsGameAndLeavesWithTheGame() async throws {
        let manager = DownloadManager(stateFile: root.appendingPathComponent("state.json"),
                                      installRoot: root.appendingPathComponent("Games"))
        manager.cli = try fakeCLI()
        XCTAssertFalse(manager.enqueueAddOn(addOn, gameId: game.id, choice: addOnChoice), "The game is not installed")

        manager.enqueue(game: game, choice: gameChoice)
        try await waitUntil(manager, game.id, .complete)
        let gamePath = try XCTUnwrap(manager.installs[game.id]?.path)

        XCTAssertTrue(manager.enqueueAddOn(addOn, gameId: game.id, choice: addOnChoice))
        XCTAssertFalse(manager.enqueueAddOn(addOn, gameId: game.id, choice: addOnChoice), "Only one time")
        try await waitUntil(manager, addOn.id, .complete)
        let install = try XCTUnwrap(manager.installs[addOn.id])
        XCTAssertEqual(install.parentId, game.id)
        XCTAssertEqual(install.path, AddOnRules.destination(gamePath: gamePath, addOnId: addOn.id).path)
        XCTAssertEqual(manager.installState(for: game.id), .installed)
        XCTAssertNotNil(AddOnRules.contentRoots(gamePath: gamePath))

        // The state file keeps the game of the add-on.
        let again = DownloadManager(stateFile: root.appendingPathComponent("state.json"),
                                    installRoot: root.appendingPathComponent("Games"))
        XCTAssertEqual(again.installs[addOn.id]?.parentId, game.id)

        // An uninstall of the game removes the add-on with the game folder.
        try "<Game><StoreId>9N4W31HSMVVD</StoreId></Game>".write(
            to: URL(fileURLWithPath: gamePath).appendingPathComponent("MicrosoftGame.config"), atomically: true, encoding: .utf8)
        try manager.uninstall(game.id)
        XCTAssertNil(manager.installs[addOn.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: install.path))
    }

    func testAnAddOnIsNotAGameFolder() async throws {
        let manager = DownloadManager(stateFile: root.appendingPathComponent("state.json"),
                                      installRoot: root.appendingPathComponent("Games"))
        manager.cli = try fakeCLI()
        manager.enqueue(game: game, choice: gameChoice)
        try await waitUntil(manager, game.id, .complete)
        manager.enqueueAddOn(addOn, gameId: game.id, choice: addOnChoice)
        try await waitUntil(manager, addOn.id, .complete)
        let other = AddOn(id: "9N1FPHFNXHKV", title: "Mysteria Ecclesiae", tileArt: nil)
        let choice = InstallChoice(productId: other.id, contentId: "x", title: other.title, platform: "Windows.Desktop",
                                   packageFormat: "MSIXVC", kind: "Durable", supported: true, downloadBytes: 1,
                                   installBytes: nil, parentProductId: addOn.id)
        XCTAssertFalse(manager.enqueueAddOn(other, gameId: addOn.id, choice: choice), "An add-on cannot be the parent")
    }
}
