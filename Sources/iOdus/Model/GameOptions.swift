import Foundation

/// The settings of one game. The runtime choice of a game is in RuntimeChoice.
struct GameOptions: Codable, Equatable {
    /// Wine's Retina mode: the game sees the screen in pixels, not in points.
    var retina = false
    /// nil: the game uses the performance overlay from Settings.
    var overlay: PerformanceOverlayMode?
    /// nil: the game chooses its display. Only Unity games can use a choice now.
    var display: DisplayChoice?
    /// DLSS through MetalFX. nil: the game's recipe decides (D3DM_ENABLE_METALFX=1), else off.
    var dlss: Bool?
    /// true: an Easy Anti-Cheat game starts without anti-cheat, offline (the
    /// player's opt-in for each game). nil or false: the game does not start.
    var withoutAntiCheat: Bool?

    /// nil: automatic, Metal 3 unless the game's recipe asks for Metal 4. Only D3DMetal 4 runtimes have both.
    var metalBackend: MetalBackend?

    /// With DLSS, D3DMetal reports an NVIDIA GPU, so some games take other code paths
    /// or warn about the driver. It is on only where the player or the recipe turns it on.
    static func wantsDLSS(_ choice: Bool?, recipe: String?) -> Bool { choice ?? (recipe == "1") }
}

/// The Metal backend of D3DMetal 4. Its Metal 4 backend needs macOS 27; the
/// Metal 3 backend runs everywhere and is the fallback for a game that fails on Metal 4.
enum MetalBackend: String, Codable, CaseIterable {
    case metal3, metal4

    var title: String { self == .metal3 ? "Metal 3" : "Metal 4" }

    static var macOS: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    /// The per-game cycle: automatic (nil), Metal 3, then Metal 4 where macOS has it.
    static func nextChoice(after choice: MetalBackend?, macOS: Int = macOS) -> MetalBackend? {
        switch choice {
        case nil: .metal3
        case .metal3: macOS >= 27 ? .metal4 : nil
        case .metal4: nil
        }
    }

    /// Whether the game runs on Metal 4. Automatic is Metal 3, except for a game whose
    /// recipe has D3DM_MTL4=1 (tested on Metal 4); the player's choice wins over the recipe.
    static func usesMetal4(_ choice: MetalBackend?, recipe: String?, macOS: Int = macOS) -> Bool {
        guard macOS >= 27 else { return false }
        switch choice {
        case .metal3: return false
        case .metal4: return true
        case nil: return recipe == "1"
        }
    }
}

/// A display that a game starts on. The name shows the choice when the
/// display is not connected.
struct DisplayChoice: Codable, Equatable {
    let id: String
    let name: String
}

/// The settings of each game (product ID), as JSON in UserDefaults.
struct GameOptionsStore {
    static let key = "gameOptions"
    let defaults: UserDefaults

    func options(_ productId: String) -> GameOptions {
        all()[productId.uppercased()] ?? GameOptions()
    }

    /// The default settings remove the entry of the game.
    func set(_ productId: String, _ options: GameOptions) {
        var map = all()
        map[productId.uppercased()] = options == GameOptions() ? nil : options
        defaults.set(try? JSONEncoder().encode(map), forKey: Self.key)
    }

    private func all() -> [String: GameOptions] {
        guard let data = defaults.data(forKey: Self.key),
              let map = try? JSONDecoder().decode([String: GameOptions].self, from: data) else { return [:] }
        return map
    }
}

/// The rows of the Game settings page.
enum GameSettingsRow: Int, CaseIterable {
    case runtime, metalBackend, dlss, display, resetDisplay, retina, performance, antiCheat, checkUpdates, showInFinder, saves, move, uninstall
}

/// The categories of the Game settings page, as on the Settings page. Each one has a
/// row that every game shows, so no category is empty.
enum GameSettingsCategory: Int, CaseIterable, SettingsTab {
    case runtime, graphics, display, files

    var title: String {
        switch self {
        case .runtime: "Runtime"
        case .graphics: "Graphics"
        case .display: "Display"
        case .files: "Files"
        }
    }

    var symbol: String {
        switch self {
        case .runtime: "cpu"
        case .graphics: "cube.transparent"
        case .display: "display"
        case .files: "folder"
        }
    }

    var rows: [GameSettingsRow] {
        switch self {
        case .runtime: [.runtime, .antiCheat]
        case .graphics: [.metalBackend, .dlss, .performance]
        case .display: [.display, .retina, .resetDisplay]
        case .files: [.checkUpdates, .showInFinder, .saves, .move, .uninstall]
        }
    }
}

extension PerformanceOverlayMode {
    /// The per-game cycle: the default from Settings (nil), then each mode.
    static func nextGameChoice(after choice: PerformanceOverlayMode?) -> PerformanceOverlayMode? {
        guard let choice else { return allCases.first }
        return choice == allCases.last ? nil : choice.next
    }
}

/// The screen size that a game sees, for the Retina row.
struct ScreenSize: Equatable {
    let points: CGSize
    let scale: CGFloat

    var pixels: CGSize { CGSize(width: points.width * scale, height: points.height * scale) }

    static func text(_ size: CGSize) -> String { "\(Int(size.width)) × \(Int(size.height))" }
}
