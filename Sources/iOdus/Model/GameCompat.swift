import Foundation

/// The game recipes: what single games need to start, by product ID. The list is
/// compat/games.json in the repository. The app has a copy (Resources), and at
/// each start it fetches the newest one, so a new recipe needs no app release.
/// A recipe is data only: a runtime ID, environment variables (only the names in
/// `allowed`), the VC++ runtime, Wine Mono, and a note for the game page.
struct GameRecipes: Equatable {
    struct Recipe: Equatable {
        var runtime: String?
        var environment: [String: String] = [:]
        var vcRuntime = false
        var wineMono = false
        var note: String?
        /// Why the game needs the recipe: the text of the file, for the Compatibility page.
        var why: String?
    }

    /// The highest file schema this app reads. A file with a higher one is ignored.
    static let schema = 1

    var version = 0
    var recipes: [String: Recipe] = [:]

    /// The variables a recipe can set: D3DMetal's settings that take a value or a
    /// switch, the OpenGL forward-compatible context of CrossOver, the PlayFab save
    /// adapter, and the AMD FSR guard. The file comes from the network, so every other name is dropped: other
    /// variables can load code (D3DM_NVNGX_PATH names a library), point Wine or the
    /// backend at other files, or force a save upload.
    static let allowedNames: Set<String> = [
        "D3DM_BOUNDS_CHECK", "D3DM_DEVICE_DESCRIPTION", "D3DM_DEVICE_ID", "D3DM_DEVICE_REVISION",
        "D3DM_DEVICE_SUBSYS", "D3DM_ENABLE_ASYNC_COMMIT", "D3DM_ENABLE_METALFX", "D3DM_EXE_OVERRIDE",
        "D3DM_FLUSH_POS_INF_TO_NAN", "D3DM_FORCE_RTZ_TEXWRITE", "D3DM_IGNORE_D3D11_RENDER_BARRIERS",
        "D3DM_LOD_BIAS", "D3DM_MAX_FPS", "D3DM_MIN_LOD_CLAMP", "D3DM_MTL4", "D3DM_MULTITHREADED_INTERFACE_ENABLE",
        "D3DM_POSITION_INVARIANCE", "D3DM_RETAIN_REFERENCES", "D3DM_SAMPLE_NAN_TO_ZERO", "D3DM_SHOW_HUD_STATS",
        "D3DM_SUPPORT_DXR", "D3DM_VENDOR_ID", "D3DM_WAIT_ON_RESET",
        "CX_FWD_COMPAT_GL_CTX", "IODUS_PLAYFAB_ADAPTER", "IODUS_FFX_GUARD",
    ]

    static func allowed(_ key: String) -> Bool { allowedNames.contains(key) }

    /// The environment of a recipe. A number or a true/false value becomes its
    /// text ("D3DM_MAX_FPS": 60 is "60"); a value of another type drops only its variable.
    static func environment(_ value: Any?) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in value as? [String: Any] ?? [:] where allowed(key) {
            switch value {
            case let text as String: result[key] = text
            case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): result[key] = number.boolValue ? "1" : "0"
            case let number as NSNumber: result[key] = number.stringValue
            default: continue
            }
        }
        return result
    }

    /// Nil for a file this app cannot use (bad JSON or a newer schema).
    static func parse(_ data: Data) -> GameRecipes? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let schema = root["schema"] as? Int, schema <= Self.schema,
              let games = root["games"] as? [[String: Any]] else { return nil }
        var result = GameRecipes(version: root["version"] as? Int ?? 0)
        for game in games {
            let environment = environment(game["environment"])
            let recipe = Recipe(runtime: game["runtime"] as? String, environment: environment,
                                vcRuntime: game["vcRuntime"] as? Bool ?? false,
                                wineMono: game["wineMono"] as? Bool ?? false, note: game["note"] as? String,
                                why: game["why"] as? String)
            for id in game["ids"] as? [String] ?? [] { result.recipes[id.uppercased()] = recipe }
        }
        return result
    }

    static func load(_ url: URL?) -> GameRecipes? {
        url.flatMap { try? Data(contentsOf: $0) }.flatMap(parse)
    }

    // MARK: - Sources

    /// The copy in the app. A `swift build` binary has none: it reads the repository file.
    static var bundledURL: URL? {
        if let url = Bundle.main.url(forResource: "compat-games", withExtension: "json") { return url }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../compat/games.json").standardizedFileURL
        return FileManager.default.fileExists(atPath: repo.path) ? repo : nil
    }

    /// The last fetched file.
    static var cachedURL: URL { GameRuntime.support.appendingPathComponent("compat-games.json") }

    static func remoteURL(_ repository: String = UpdateCheck.repository) -> URL? {
        URL(string: "https://raw.githubusercontent.com/\(repository)/HEAD/compat/games.json")
    }

    /// The newer of the app's copy and the last fetched file.
    static func newest(_ files: [GameRecipes?]) -> GameRecipes {
        files.compactMap { $0 }.max { $0.version < $1.version } ?? GameRecipes()
    }

    nonisolated(unsafe) static var current = newest([load(bundledURL), load(cachedURL)])

    /// Fetches the repository file. A newer version replaces the recipes and is kept
    /// for the next start. Without internet, the recipes stay as they are.
    static func refresh() async {
        guard let url = remoteURL(),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let fetched = parse(data), fetched.version > current.version else { return }
        try? FileManager.default.createDirectory(at: GameRuntime.support, withIntermediateDirectories: true)
        try? data.write(to: cachedURL, options: .atomic)
        await MainActor.run { current = fetched }
    }
}

/// What iOdus asks of the recipes at a game start.
enum GameCompat {
    static let d3dmetal4Runtime = RuntimeDownload.crossoverD3DMetal4.id

    static func recipe(_ productId: String) -> GameRecipes.Recipe? {
        GameRecipes.current.recipes[productId.uppercased()]
    }

    static func needsVCRuntime(_ productId: String) -> Bool { recipe(productId)?.vcRuntime ?? false }

    static func needsWineMono(_ productId: String) -> Bool { recipe(productId)?.wineMono ?? false }

    /// A game that runs only with one runtime uses it when it is installed and the
    /// player did not choose a runtime for the game.
    static func requiredRuntime(for productId: String) -> String? { recipe(productId)?.runtime }

    static func environment(for productId: String) -> [String: String] { recipe(productId)?.environment ?? [:] }

    static func note(for productId: String) -> String? { recipe(productId)?.note }
}
