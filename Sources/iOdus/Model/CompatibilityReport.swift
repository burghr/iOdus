import AppKit
import Foundation

/// What iOdus changes for a game, in words: the game's recipe, and what iOdus does by
/// itself. The second page of Compatibility shows it.
struct CompatibilityReport: Equatable {
    struct Line: Hashable {
        var symbol: String
        var title: String
        var detail: String?
        var value: String?
    }

    struct Section: Hashable {
        var title: String
        var lines: [Line] = []
        var text: String?
    }

    var sections: [Section] = []

    /// The number of changes. The reason and the technical details are text, not lines.
    var changeCount: Int { sections.reduce(0) { $0 + $1.lines.count } }

    /// The environment variables of a recipe, as sentences. The GPU variables are one line.
    static func describe(environment: [String: String]) -> [Line] {
        var env = environment
        var lines: [Line] = []
        let gpuKeys = ["D3DM_VENDOR_ID", "D3DM_DEVICE_ID", "D3DM_DEVICE_DESCRIPTION", "D3DM_DEVICE_REVISION", "D3DM_DEVICE_SUBSYS"]
        if gpuKeys.contains(where: { env[$0] != nil }) {
            let name = env["D3DM_DEVICE_DESCRIPTION"] ?? "another graphics card"
            lines.append(Line(symbol: "cpu", title: "Shows the game \(name)",
                              detail: "D3DMetal reports this graphics card to the game instead of the Mac's GPU."))
            gpuKeys.forEach { env[$0] = nil }
        }
        for (key, value) in env.sorted(by: { $0.key < $1.key }) {
            lines.append(line(key, value))
        }
        return lines
    }

    private static func line(_ key: String, _ value: String) -> Line {
        let on = value != "0"
        switch key {
        case "D3DM_EXE_OVERRIDE":
            return Line(symbol: "theatermasks", title: "Tells D3DMetal the game is \(value)",
                        detail: "D3DMetal turns some features on only for that game.")
        case "IODUS_PLAYFAB_ADAPTER":
            return Line(symbol: "icloud", title: "Uses the PlayFab save proxy",
                        detail: "The game's own save library does not work in Wine.")
        case "IODUS_FFX_GUARD":
            return Line(symbol: "shield", title: "Uses the AMD FSR guard",
                        detail: "It refuses graphics pipelines that crash Apple's shader converter.")
        case "CX_FWD_COMPAT_GL_CTX":
            return Line(symbol: "square.stack.3d.up", title: "Asks for an OpenGL context that macOS has",
                        detail: "macOS has only forward-compatible OpenGL contexts.")
        case "D3DM_MTL4":
            return Line(symbol: "cube.transparent", title: on ? "Allows the Metal 4 backend" : "Keeps the game on Metal 3")
        case "D3DM_ENABLE_METALFX":
            return Line(symbol: "sparkles", title: on ? "Turns on DLSS through MetalFX" : "Turns off DLSS through MetalFX")
        case "D3DM_SUPPORT_DXR":
            return Line(symbol: "light.max", title: on ? "Turns on ray tracing" : "Turns off ray tracing")
        case "D3DM_MAX_FPS":
            return Line(symbol: "speedometer", title: "Limits the frame rate to \(value) FPS")
        default:
            return Line(symbol: "terminal", title: "Sets \(key) to \(value)")
        }
    }
}

extension AppModel {
    /// The source of the recipes, for the "Open on GitHub" row.
    var recipeSourceURL: URL? { URL(string: "https://github.com/\(UpdateCheck.repository)/blob/HEAD/compat/games.json") }

    func compatibilityReport(for game: Game) -> CompatibilityReport {
        var report = CompatibilityReport()
        let recipe = GameCompat.recipe(game.id)
        let runtime = runtime(for: game)
        let options = gameOptions.options(game.id)

        var lines: [CompatibilityReport.Line] = []
        if let recipe {
            if let id = recipe.runtime {
                let name = runtimes.first { $0.id == id }?.displayName
                    ?? RuntimeDownload.published.first { $0.id == id }?.name ?? id
                let chosen = runtimeChoice.gameID(game.id)
                let installed = runtimes.contains { $0.id == id }
                let (detail, value): (String, String) =
                    if let chosen, chosen != id {
                        ("You chose \(runtime.displayName) for this game, so this runtime is not used.", "Not used")
                    } else if installed {
                        ("The game needs this runtime.", "Installed")
                    } else {
                        ("The game needs this runtime. Download it on the Runtimes page.", "Not installed")
                    }
                lines.append(.init(symbol: "cpu", title: "Runs on \(name)", detail: detail, value: value))
            }
            if recipe.vcRuntime, runtime.installsVCRuntime {
                lines.append(.init(symbol: "shippingbox", title: "Installs Microsoft's Visual C++ runtime",
                                   detail: "Wine's own copies of some of its DLLs are not complete.",
                                   value: VCRuntime.isInstalled(prefix: runtime.prefix) ? "Installed" : "At the next start"))
            }
            if recipe.wineMono {
                lines.append(.init(symbol: "shippingbox", title: "Installs Wine Mono \(WineMono.version)",
                                   detail: "Wine's .NET runtime, for the parts of the game written in .NET.",
                                   value: WineMono.isInstalled(in: runtime.root) ? "Installed" : "At the next start"))
            }
            lines += CompatibilityReport.describe(environment: recipe.environment)
        }

        // What iOdus finds in the game files, for every game.
        if let path = downloads.installs[game.id]?.path {
            let folder = URL(fileURLWithPath: path)
            if let config = GameConfig.executable(in: folder) {
                // The game starts this executable; with Easy Anti-Cheat, the real one behind the launcher.
                let target = GameConfig.easyAntiCheatTarget(in: folder, exe: config)
                let exe = target ?? config
                // While the option is off, the main page shows it as a task.
                if target != nil, options.withoutAntiCheat == true {
                    lines.append(.init(symbol: "shield.slash", title: "Starts the game without Easy Anti-Cheat",
                                       detail: "You turned this on in the game settings, so the game starts in its offline mode. \(GameConfig.antiCheatWarning)"))
                }
                let exeFolder = exe.split(whereSeparator: { $0 == "\\" || $0 == "/" }).dropLast()
                    .reduce(folder) { $0.appendingPathComponent(String($1)) }
                if FileManager.default.fileExists(atPath: exeFolder.appendingPathComponent("xgameruntime.dll").path) {
                    lines.append(.init(symbol: "arrow.triangle.swap", title: "Uses the Xbox game runtime of iOdus",
                                       detail: "The game ships its own copy, and that copy does not run in Wine."))
                }
            }
        }
        if !lines.isEmpty { report.sections.append(.init(title: "Changes", lines: lines)) }

        if let why = recipe?.why { report.sections.append(.init(title: "Why", text: why)) }

        if let recipe {
            var technical = ["Recipe version \(GameRecipes.current.version)"]
            if let id = recipe.runtime { technical.append("runtime: \(id)") }
            if recipe.vcRuntime { technical.append("vcRuntime: true") }
            if recipe.wineMono { technical.append("wineMono: true") }
            technical += recipe.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            report.sections.append(.init(title: "Technical details", text: technical.joined(separator: "\n")))
        }
        return report
    }
}
