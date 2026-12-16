import XCTest
@testable import iOdus

final class GameRecipesTests: XCTestCase {
    func testTheRepositoryFileParses() throws {
        let recipes = try XCTUnwrap(GameRecipes.load(GameRecipes.bundledURL))
        XCTAssertGreaterThan(recipes.version, 0)
        XCTAssertEqual(recipes.recipes["9NR1R1XWLCNB"]?.runtime, GameCompat.d3dmetal4Runtime, "Forza Horizon 6")
        XCTAssertEqual(recipes.recipes["9NR1R1XWLCNB"]?.vcRuntime, true)
        XCTAssertEqual(recipes.recipes["9N4PT8HGCDHQ"]?.runtime, GameCompat.d3dmetal4Runtime, "Gears of War: E-Day")
        XCTAssertNotNil(recipes.recipes["9N4PT8HGCDHQ"]?.note)
        XCTAssertEqual(recipes.recipes["9N4PT8HGCDHQ"]?.wineMono, true, "Its speech DLLs are mixed-mode .NET")
    }

    /// Downloads Wine Mono from WineHQ (40 MB) into a scratch runtime folder.
    func testWineMonoInstallsIntoTheRuntime() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["IODUS_LIVE"] == "1")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("iodus-mono-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let runtime = GameRuntime.from(manifest: RuntimeManifest(id: "t", name: "t", wineVersion: "11.0", wine: "bin/wine",
                                                  wineserver: "bin/wineserver", components: [], overrides: [:]),
                        root: root, prefix: root.appendingPathComponent("prefix"), usesBundle: false)
        XCTAssertFalse(WineMono.isInstalled(in: root))
        try await runtime.installWineMono()
        XCTAssertTrue(WineMono.isInstalled(in: root))
    }

    func testARecipeSetsOnlyAllowedVariables() throws {
        let names = ["DYLD_INSERT_LIBRARIES", "WINEPREFIX", "WINEDLLOVERRIDES", "WINE_BUILTIN_BY_FILE_NAME", "XODUS_SAVE_SYNC",
                     "XODUS_OFFLINE_IDENTITY", "XODUS_ACCOUNT_HASH", "XODUS_CONTENT_ROOTS", "IODUS_XODUS_CLI",
                     "IODUS_WINE_LOADER", "IODUS_REAL_D3D11", "IODUS_REAL_WINHTTP", "HB_D3D12_REAL", "IODUS_FFX_GUARD_DLL",
                     "CX_APPLEGPTK_LIBD3DSHARED_PATH", "d3dm_mtl4", "D3DM_", "D3DM_NVNGX_PATH", "D3DM_ALLOW_HOOKING",
                     "D3DM_DXIL_PROCESS_DEBUG_INFORMATION", "D3DM_SOMETHING_NEW"]
        let blocked = names.map { "\"\($0)\":\"x\"" }.joined(separator: ",")
        let json = #"{"schema":1,"version":2,"games":[{"ids":["abc"],"environment":{"#
            + blocked + #","D3DM_MTL4":"0","CX_FWD_COMPAT_GL_CTX":"1","IODUS_PLAYFAB_ADAPTER":"1","IODUS_FFX_GUARD":"1"}}]}"#
        let recipes = try XCTUnwrap(GameRecipes.parse(Data(json.utf8)))
        XCTAssertEqual(recipes.recipes["ABC"]?.environment,
                       ["D3DM_MTL4": "0", "CX_FWD_COMPAT_GL_CTX": "1", "IODUS_PLAYFAB_ADAPTER": "1",
                        "IODUS_FFX_GUARD": "1"])
    }

    func testANumberOrBoolValueBecomesTextAndABadValueDropsOnlyItsVariable() throws {
        let json = #"{"schema":1,"version":2,"games":[{"ids":["abc"],"environment":{"D3DM_MAX_FPS":60,"D3DM_ENABLE_METALFX":true,"D3DM_LOD_BIAS":1.5,"D3DM_LIST":[1],"D3DM_MTL4":"0"}}]}"#
        let recipes = try XCTUnwrap(GameRecipes.parse(Data(json.utf8)))
        XCTAssertEqual(recipes.recipes["ABC"]?.environment,
                       ["D3DM_MAX_FPS": "60", "D3DM_ENABLE_METALFX": "1", "D3DM_LOD_BIAS": "1.5", "D3DM_MTL4": "0"])
    }

    func testAFileWithANewerSchemaIsIgnored() {
        XCTAssertNil(GameRecipes.parse(Data(#"{"schema":2,"version":9,"games":[]}"#.utf8)))
        XCTAssertNil(GameRecipes.parse(Data("not json".utf8)))
    }

    func testTheNewestVersionWins() {
        let old = GameRecipes(version: 1), new = GameRecipes(version: 3)
        XCTAssertEqual(GameRecipes.newest([old, nil, new]).version, 3)
        XCTAssertEqual(GameRecipes.newest([nil]).version, 0)
    }

    func testTheRemoteFileIsTheRepositoryFile() {
        XCTAssertEqual(GameRecipes.remoteURL("burghr/iOdus")?.absoluteString,
                       "https://raw.githubusercontent.com/burghr/iOdus/HEAD/compat/games.json")
    }
}

final class CompatibilityReportTests: XCTestCase {
    func testTheGPUVariablesAreOneLine() {
        let lines = CompatibilityReport.describe(environment: [
            "D3DM_VENDOR_ID": "0x8086", "D3DM_DEVICE_ID": "0x56a1",
            "D3DM_DEVICE_DESCRIPTION": "Intel(R) Arc(TM) A750 Graphics", "IODUS_PLAYFAB_ADAPTER": "1",
        ])
        XCTAssertEqual(lines.map(\.title), ["Shows the game Intel(R) Arc(TM) A750 Graphics", "Uses the PlayFab save proxy"])
    }

    func testAnUnknownVariableIsShownAsItIs() {
        XCTAssertEqual(CompatibilityReport.describe(environment: ["SOME_FLAG": "2"]).map(\.title), ["Sets SOME_FLAG to 2"])
        XCTAssertEqual(CompatibilityReport.describe(environment: ["D3DM_MTL4": "0"]).map(\.title), ["Keeps the game on Metal 3"])
    }

    func testTheRecipeKeepsItsReason() throws {
        let recipes = try XCTUnwrap(GameRecipes.load(GameRecipes.bundledURL))
        XCTAssertNotNil(recipes.recipes["9NR1R1XWLCNB"]?.why)
        XCTAssertNotNil(recipes.recipes["9N4PT8HGCDHQ"]?.why)
    }
}
